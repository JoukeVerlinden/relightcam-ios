import SwiftUI

struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ProjectView: View {
    @Bindable var project: Project
    /// shows another scan's page, or the camera for a new scan
    var open: (Project) -> Void = { _ in }
    var capture: (Project) -> Void = { _ in }
    @Environment(ProjectStore.self) private var store
    @State private var basis: RTIBasis = .hsh
    @State private var maxSide = 1536
    @State private var building = false
    @State private var buildProgress = 0.0
    @State private var buildStatus = ""
    @State private var errorText: String?
    @State private var share: ShareItem?
    @State private var exporting = false
    @State private var showCapture = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var showPhotos = false
    @State private var showViewer = false
    @State private var showSphere = false
    @State private var showPallet = false
    @State private var showCloth = false
    @State private var importingLights = false
    @State private var lightsNote: String?
    @State private var showJoin = false

    var body: some View {
        ScrollViewReader { proxy in
        Page(over: kind, title: project.meta.name,
             sub: "Made \(project.meta.created.formatted(date: .abbreviated, time: .shortened))") {
            about
            VStack(alignment: .leading, spacing: 0) {
                if project.isWhiteSheet {
                    whiteStep
                } else {
                    if !project.isRTIOnly {
                        lightsStep
                        PalletSection(project: project, open: $showPallet)
                        buildStep
                    }
                    viewStep.id("view")
                    if !project.isRTIOnly { pieceStep }
                    shareStep
                }
            }
        }
        .onAppear {
            // recording hook: show the View section
            if ProcessInfo.processInfo.arguments.contains("-scroll-view") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { withAnimation { proxy.scrollTo("view", anchor: .center) } }
            }
        }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Rename") { newName = project.meta.name; renaming = true }
            }
        }
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { project.meta.name = n; project.save() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .fileImporter(isPresented: $importingLights, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): loadLightFile(url)
            case .failure(let e): errorText = e.localizedDescription
            }
        }
        .fullScreenCover(isPresented: $showCapture) { CaptureView(project: project) }
        .navigationDestination(isPresented: $showPhotos) { FramesView(project: project) }
        .navigationDestination(isPresented: $showViewer) { ViewerView(project: project) }
        .navigationDestination(isPresented: $showSphere) { SphereView(project: project) }
        .navigationDestination(isPresented: $showPallet) { PalletView(project: project) }
        .navigationDestination(isPresented: $showCloth) { ClothViewerView(project: project) }
        .navigationDestination(isPresented: $showJoin) { JoinView(start: project, open: open) }
        .onAppear {
            if let b = project.meta.rti?.basis { basis = b }
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-open-viewer") && project.hasRTI { showViewer = true }
            if args.contains("-open-photos") { showPhotos = true }
            if args.contains("-open-sphere") { showSphere = true }
            if args.contains("-open-capture") { showCapture = true }
            if args.contains("-open-pallet") { showPallet = true }
            if args.contains("-open-join") { showJoin = true }
            if args.contains("-open-cloth") && project.hasRTI { showCloth = true }
        }
    }

    // MARK: parts of the page

    private var kind: String {
        if project.isImportedRTI { return "Imported RTI" }
        if project.isJoined { return "Joined scans" }
        return project.isWhiteSheet ? "White sheet" : "Scan"
    }

    /// what this scan is: a photo, its lights from above and the numbers
    private var about: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                FrameThumb(url: project.thumbnailURL, maxPixel: 900).aspectRatio(4 / 3, contentMode: .fit)
                if project.lightsAreCurrent && !project.isRTIOnly {
                    VStack(spacing: 4) {
                        LightPlan(directions: project.lightDirections, grey: Set(project.meta.excluded))
                        Text("Seen from above").font(.inter(.caption2)).foregroundStyle(Look.dim)
                    }
                    .frame(maxWidth: 150)
                }
            }
            Facts(rows: facts)
            if project.isJoined {
                Text("Made from \((project.meta.joined ?? []).joined(separator: ", ")). It can be viewed, draped and shared. To change it, join the scans again.").hint()
            } else if project.isImportedRTI {
                Text("A relight web-format RTI without its photos: it can be viewed, draped and shared, but not rebuilt.").hint()
            } else {
                HStack(spacing: 10) {
                    Button { showPhotos = true } label: { Label("Photos", systemImage: "photo.stack") }
                        .buttonStyle(.box).disabled(project.meta.frames.isEmpty)
                    Button { showCapture = true } label: { Label("Take photos", systemImage: "camera") }.buttonStyle(.box)
                }
            }
        }
    }

    private var facts: [(String, String)] {
        if project.isRTIOnly {
            guard let r = project.meta.rti else { return [] }
            var rows = [("RTI", "\(r.basis.rawValue.uppercased()), \(r.width) × \(r.height)")]
            if let n = project.meta.joined?.count { rows.insert(("Scans", "\(n)"), at: 0) }
            if let mm = project.meta.pixelSizeMM {
                rows.append(("Size", String(format: "%.0f × %.0f mm", mm * Double(r.width), mm * Double(r.height))))
            }
            return rows
        }
        let out = project.meta.excluded.count, count = project.meta.frames.count
        var rows = [("Photos", out > 0 ? "\(count), \(out) left out" : "\(count)")]
        if project.meta.frameWidth > 0 { rows.append(("Photo size", "\(project.meta.frameWidth) × \(project.meta.frameHeight)")) }
        if let mm = project.framePixelSizeMM { rows.append(("Scale", String(format: "%.4f mm per pixel", mm))) }
        return rows
    }

    private var lightsStep: some View {
        Step(number: 1, title: "Light directions", stage: project.lightsAreCurrent ? .done : .now) {
            if project.lightsAreCurrent {
                let all = project.meta.frames.count, n = project.usableIndices.count
                let from = project.meta.lightsFrom.map { "The directions come from \($0). No sphere needed." }
                    ?? "The directions were found on the sphere. Good coverage is dots all around, at several heights."
                Text((n == all ? "All \(all) photos can be used. " : "\(n) of \(all) photos can be used. ") + from).hint()
            } else {
                Text("For each photo, relightCam needs to know where its light was: from the light dome's .lp file, or from the reflection on a shiny sphere.").hint()
            }
            Button { showSphere = true } label: {
                Label(project.meta.lightsFrom != nil ? "Use the sphere instead"
                      : project.lightsAreCurrent ? "Adjust sphere and detect again" : "Mark sphere and detect lights",
                      systemImage: "circle.dashed")
            }
            .buttonStyle(BoxButton(main: !project.lightsAreCurrent))
            .disabled(project.meta.frames.isEmpty)
            Menu {
                Button { importingLights = true } label: { Label("From an .lp file…", systemImage: "doc.badge.plus") }
                Button { applyLights(Self.uaDomeLights, text: nil) } label: {
                    Label(DomeMIDI.defaultLightsName, systemImage: "light.recessed")
                }
                .disabled(Self.uaDomeLights == nil)
            } label: {
                Label(project.meta.lightsFrom != nil ? "Use another .lp file" : "Use a dome's .lp file", systemImage: "light.recessed")
                    .modifier(BoxLook())
            }
            .disabled(project.meta.frames.isEmpty)
            if let lightsNote { Text(lightsNote).hint() }
        }
    }

    private var buildStep: some View {
        let ready = project.usableIndices.count >= basis.nCoeffs + 2, done = project.hasRTI && !project.palletNeedsRebuild && !lightNeedsRebuild
        return Step(number: 3, title: project.hasRTI ? "RTI" : "Build the RTI", stage: done ? .done : ready ? .now : .later) {
            if let r = project.meta.rti, project.hasRTI {
                Text(verbatim: "\(r.basis.rawValue.uppercased()), \(r.width) × \(r.height), from \(r.lightsUsed) photos, built in \(String(format: "%.1f", r.seconds)) s.").hint()
                if lightNeedsRebuild {
                    Warning(r.light == nil ? "This RTI was built without light correction. Rebuild it to even out the light." : "You scanned a white sheet after this. Rebuild the RTI to use it.")
                } else if let l = r.light { Text(l).hint() }
            }
            if building {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: buildProgress)
                    Text(buildStatus).hint()
                }
            } else {
                MenuField(title: "Basis", value: basis.title, selection: $basis) {
                    ForEach(RTIBasis.allCases) { Text($0.title).tag($0) }
                }
                MenuField(title: "Resolution", value: "\(maxSide) px", selection: $maxSide) {
                    ForEach([1024, 1536, 2048], id: \.self) { Text(verbatim: "\($0) px").tag($0) }
                }
                Button { Task { await build() } } label: { Label(project.hasRTI ? "Rebuild RTI" : "Build RTI", systemImage: "cube.transparent") }
                    .buttonStyle(BoxButton(main: !done))
                    .disabled(!ready)
            }
            if project.meta.leds != nil && store.whiteSheet(for: project) == nil {
                Text("The app evens out the light by itself. For the best result, scan a plain white sheet once with the same zoom.").hint()
                Button { newScan("White sheet") { $0.white = true } } label: { Label("Scan a white sheet", systemImage: "doc") }.buttonStyle(.box)
            }
            Text("HSH handles shinier materials; PTM is the classic format. Both use relight's math and open in relight's OpenLIME viewer.").hint()
        }
    }

    private var viewStep: some View {
        Step(number: project.isRTIOnly ? nil : 4, title: "View", stage: project.hasRTI ? .now : .later) {
            if !project.hasRTI { Text("Move the light over the textile, or drape it in 3D.").hint() }
            Button { showViewer = true } label: { Label("Open relightable image", systemImage: "light.max") }
                .buttonStyle(BoxButton(main: project.hasRTI)).disabled(!project.hasRTI)
            Button { showCloth = true } label: { Label("Open in 3D cloth viewer", systemImage: ClothSupport.dressSymbol) }
                .buttonStyle(.box).disabled(!project.hasRTI)
        }
    }

    private var shareStep: some View {
        Step(title: "Save and share", stage: .now) {
            VStack(spacing: 0) {
                Button { export { try Exporter.exportRTI(project) } } label: {
                    Label("RTI (relight format and web viewer)", systemImage: "square.and.arrow.up")
                }
                .disabled(!project.hasRTI || exporting)
                if !project.isRTIOnly {
                    Button { export { try Exporter.exportCapture(project) } } label: {
                        Label("Photos and .lp file for RelightLab", systemImage: "square.and.arrow.up.on.square")
                    }
                    .disabled(project.meta.frames.isEmpty || exporting)
                }
            }
            .buttonStyle(.row)
            if exporting { ProgressView() }
            Text("Projects are also in the Files app under On My iPhone › relightCam › Projects.").hint()
        }
    }

    /// a cloth that is larger than the dome
    private var pieceStep: some View {
        let n = store.pieces(of: project).count
        return Step(title: "Larger than the dome", stage: .now) {
            Text(n > 1 ? "This is one of \(n) scans of the same cloth."
                 : "Slide the cloth along and scan the next piece. The app finds the edge of this scan by itself and joins the pieces into one RTI.").hint()
            Button {
                newScan(project.meta.name.replacingOccurrences(of: #", piece \d+$"#, with: "", options: .regularExpression) + ", piece \(n + 1)", stamp: false) {
                    $0.follows = PieceLink(scan: project.folder, moved: project.meta.follows?.moved ?? .left)
                }
            } label: { Label("Scan the next piece", systemImage: "rectangle.righthalf.inset.filled.arrow.right") }
                .buttonStyle(.box).disabled(project.meta.frames.isEmpty)
            if n > 1 {
                Button { showJoin = true } label: { Label("Join \(n) scans", systemImage: "rectangle.split.3x1") }.buttonStyle(BoxButton(main: true))
            }
        }
    }

    private var whiteStep: some View {
        Step(title: "What this is for", stage: .now) {
            Text("This scan shows how each LED lights the picture. Scans with the same zoom use it by themselves to even out their light. Rebuild the RTI of older scans to use it there too.").hint()
            Text("Scan the sheet again when you change the zoom or the height of the phone.").hint()
        }
    }

    /// Opens the camera for a new scan with the zoom and white balance of this one.
    private func newScan(_ name: String, stamp: Bool = true, _ set: (inout ProjectMeta) -> Void) {
        do {
            let p = try store.create(name: stamp ? ProjectStore.timestampName(name) : name, source: "camera")
            p.meta.like = project.meta.setup
            set(&p.meta)
            p.save()
            capture(p)
        } catch { errorText = error.localizedDescription }
    }

    /// built before the app evened out the light, or before the white sheet was scanned
    private var lightNeedsRebuild: Bool {
        guard project.hasRTI, let r = project.meta.rti, !project.isRTIOnly else { return false }
        if r.light == nil { return true }
        return store.whiteSheet(for: project).map { $0.meta.created > r.date } ?? false
    }

    /// The bundled UAntwerpen dome (the same file the dome capture uses by default).
    static let uaDomeLights: LightPositions? = {
        guard let url = Bundle.main.url(forResource: "DomeDefault.lp", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return try? LightPositions.parse(text, name: DomeMIDI.defaultLightsName)
    }()

    private func loadLightFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw LightPositions.ParseError.empty
            }
            applyLights(try LightPositions.parse(text, name: url.lastPathComponent), text: text)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func applyLights(_ lights: LightPositions?, text: String?) {
        guard let lights else { return }
        do {
            let r = try project.applyLightFile(lights, text: text)
            let n = project.meta.frames.count
            let how = r.method == .names ? "matched by file name" : "line 1 is photo 1, and so on"
            lightsNote = r.matched == n
                ? "All \(n) photos got a light direction (\(how))."
                : "\(r.matched) of \(n) photos got a light direction (\(how)). The others are left out of the RTI."
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func export(_ work: @escaping () throws -> URL) {
        exporting = true
        Task.detached(priority: .userInitiated) {
            do {
                let url = try work()
                await MainActor.run { exporting = false; share = ShareItem(url: url) }
            } catch {
                await MainActor.run { exporting = false; errorText = error.localizedDescription }
            }
        }
    }

    private func build() async {
        let idx = project.usableIndices
        guard let hs = project.meta.highlights else { return }
        let frames = idx.map { project.frameURLs[$0] }
        let lights = idx.map { hs[$0].dir }
        let b = basis, side = maxSide, out = project.rtiDir
        // keep the cloth viewer's cutout across rebuilds (the builder recreates rti/)
        let savedMask = try? Data(contentsOf: out.appendingPathComponent("mask.png"))
        let pixelSize: (Int) -> Double? = { [project] w in project.rtiPixelSizeMM(rtiWidth: w) }
        let pallet = project.meta.pallet, colour = pallet?.fit
        let white = project.whitePhotos(from: store.whiteSheet(for: project))
        building = true
        buildProgress = 0
        buildStatus = "Starting…"
        do {
            let (r, note) = try await Task.detached(priority: .userInitiated) {
                Task { @MainActor in buildStatus = "Evening out the light" }
                let light = LightField.best(frames, lights: lights, white: white)
                let r = try RTIBuilder.build(frames: frames, lights: lights, basis: b, maxSide: side, output: out, pixelSizeMM: pixelSize, colour: colour, light: light.field) { p, s in
                    Task { @MainActor in buildProgress = p; buildStatus = s }
                }
                return (r, light.note)
            }.value
            project.meta.rti = RTIMeta(basis: b, width: r.width, height: r.height, lightsUsed: r.lightsUsed, date: Date(), seconds: r.seconds,
                                       colour: colour == nil ? nil : pallet?.reference?.name, light: note)
            project.save()
            if let savedMask { try? savedMask.write(to: out.appendingPathComponent("mask.png")) }
            else if project.meta.source == "demo-textile" { DemoMask.write(for: project) }
        } catch {
            errorText = error.localizedDescription
        }
        building = false
    }
}

/// Async thumbnail loader with a small shared cache.
struct FrameThumb: View {
    let url: URL?
    var maxPixel = 240
    @State private var image: UIImage?
    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        Look.pale
        .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: url) {
            guard let url else { return }
            let key = "\(maxPixel) \(url.path)" as NSString
            if let c = Self.cache.object(forKey: key) { image = c; return }
            let px = maxPixel
            let img: UIImage? = await Task.detached(priority: .utility) {
                ImageUtils.load(url, maxPixel: px).map { UIImage(cgImage: $0) }
            }.value
            if let img { Self.cache.setObject(img, forKey: key); image = img }
        }
    }
}

struct FramesView: View {
    @Bindable var project: Project
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 12, alignment: .top)]

    var body: some View {
        Page(over: project.meta.name, title: "Photos",
             sub: project.lightsAreCurrent ? "Tap a photo to leave it out of the RTI (e.g. a blurred shot or a wrong highlight). Tap again to use it." : nil) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(project.meta.frames.indices, id: \.self) { photo($0) }
            }
        }
    }

    private func photo(_ i: Int) -> some View {
        let out = project.meta.excluded.contains(i)
        let bad = project.lightsAreCurrent && !(project.meta.highlights?[i].valid ?? false)
        return Button { toggle(i) } label: {
            VStack(alignment: .leading, spacing: 4) {
                FrameThumb(url: project.frameURLs[i]).aspectRatio(4 / 3, contentMode: .fit)
                    .opacity(out ? 0.35 : 1)
                    .overlay { if out { Cross().stroke(Look.red, lineWidth: 1.5) } }
                HStack(spacing: 4) {
                    Text(project.photoLabel(i)).monospacedDigit()
                    if bad && !out { Image(systemName: "exclamationmark.triangle").foregroundStyle(Look.red) }
                }
                .font(.inter(.caption)).foregroundStyle(Look.dim)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photo \(project.photoLabel(i))" + (out ? ", left out" : bad ? ", no light direction" : ""))
    }

    private func toggle(_ i: Int) {
        guard project.lightsAreCurrent else { return }
        if let k = project.meta.excluded.firstIndex(of: i) { project.meta.excluded.remove(at: k) } else { project.meta.excluded.append(i) }
        project.save()
    }
}

/// Two diagonals: this photo is left out.
struct Cross: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
    }
}
