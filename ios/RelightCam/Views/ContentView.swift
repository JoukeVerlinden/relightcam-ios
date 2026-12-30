import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(ProjectStore.self) private var store
    @State private var path: [Project] = []
    @State private var captureProject: Project?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showRTIImporter = false
    @State private var showHelp = false
    @State private var busy: String?
    @State private var errorText: String?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.projects.isEmpty {
                    CoverView(newCapture: newCapture, demo: { Task { await makeDemo(.textile) } }, help: { showHelp = true })
                } else {
                    List {
                        PageHead(over: "relightCam", title: "Your scans")
                            .listRowSeparator(.hidden).listRowBackground(Look.page)
                            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 10, trailing: 20))
                        ForEach(store.projects) { p in
                            NavigationLink(value: p) { ProjectRow(project: p) }
                                .listRowBackground(Look.page).listRowSeparatorTint(Look.line)
                                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 16))
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        }
                        .onDelete { idx in idx.map { store.projects[$0] }.forEach(store.delete) }
                        Text("Scans are kept on this iPhone: in the Files app under On My iPhone › relightCam › Projects.").hint()
                            .listRowSeparator(.hidden).listRowBackground(Look.page)
                            .listRowInsets(EdgeInsets(top: 16, leading: 20, bottom: 24, trailing: 20))
                    }
                    .listStyle(.plain)
                    .background(Look.page)
                    .titleOnPage("relightCam")
                }
            }
            // a second file importer must sit on another view than the photo importer
            .fileImporter(isPresented: $showRTIImporter, allowedContentTypes: [.zip, .folder]) { result in
                if case .success(let url) = result { Task { await importRTI(url) } }
            }
            .navigationDestination(for: Project.self) { ProjectView(project: $0, open: { path = [$0] }, capture: { captureProject = $0 }) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHelp = true } label: { Image(systemName: "questionmark.circle") }.accessibilityLabel("How it works")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button { showPhotoPicker = true } label: { Label("Import from Photos", systemImage: "photo.on.rectangle") }
                        Button { showFileImporter = true } label: { Label("Import from Files (photos, with or without .lp)", systemImage: "folder") }
                        Button { showRTIImporter = true } label: { Label("Import an RTI (relight .zip or folder)", systemImage: "cube.transparent") }
                        Button { Task { await makeDemo(.tablet) } } label: { Label("Demo capture: embossed tablet", systemImage: "wand.and.stars") }
                        Button { Task { await makeDemo(.textile) } } label: { Label("Demo capture: silk textile", systemImage: "wand.and.stars.inverse") }
                    } label: { Image(systemName: "square.and.arrow.down") }.accessibilityLabel("Import")
                    Button { newCapture() } label: { Image(systemName: "camera") }.accessibilityLabel("New capture")
                }
            }
            .overlay {
                if let busy { BusyBox(busy) }
            }
        }
        .fullScreenCover(item: $captureProject) { p in
            CaptureView(project: p) {
                if p.meta.frames.isEmpty { store.delete(p) } else { path = [p] }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: nil, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items); photoItems = [] }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image, .item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await importFiles(urls) } }
        }
        .sheet(isPresented: $showHelp) { HelpView() }
        .task {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-autorun-textile") { await autorun(.textile) } else if args.contains("-autorun") { await autorun(.tablet) }
            if args.contains("-open-help") { showHelp = true }
            #if DEBUG
            // test hook -open-project <name>
            if let i = args.firstIndex(of: "-open-project"), i + 1 < args.count,
               let p = store.projects.first(where: { $0.meta.name == args[i + 1] }) { path = [p] }
            // test hook -import-rti <path>: import an RTI zip or folder as the menu does
            // (a relative path is taken inside the app's Documents folder, for testing on a phone)
            if let i = args.firstIndex(of: "-import-rti"), i + 1 < args.count {
                let a = args[i + 1]
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                await importRTI(a.hasPrefix("/") ? URL(fileURLWithPath: a) : docs.appendingPathComponent(a))
            }
            #endif
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    private func newCapture() {
        do { captureProject = try store.create(name: ProjectStore.timestampName("Capture"), source: "camera") } catch { errorText = error.localizedDescription }
    }

    private func finishImport(_ p: Project, names: [String]) {
        guard let first = names.first, let size = ImageUtils.orientedSize(of: p.framesDir.appendingPathComponent(first)) else {
            store.delete(p)
            errorText = "No readable images were imported."
            return
        }
        p.meta.frames = names
        p.meta.frameWidth = size.width
        p.meta.frameHeight = size.height
        p.save()
        path = [p]
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard let p = try? store.create(name: ProjectStore.timestampName("Import"), source: "photos") else { return }
        busy = "Importing \(items.count) photos…"
        var names: [String] = []
        for (i, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let name = String(format: "frame_%03d.%@", i, ext)
            if (try? data.write(to: p.framesDir.appendingPathComponent(name))) != nil { names.append(name) }
        }
        busy = nil
        finishImport(p, names: names)
    }

    /// Photos from Files, optionally with a relight .lp (a dome's light positions): the photos then get their
    /// light directions straight away, so no sphere is needed (see LightFileMatch).
    private func importFiles(_ urls: [URL]) async {
        let lpURL = urls.first { $0.pathExtension.lowercased() == "lp" }
        let images = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) ?? false }
        guard !images.isEmpty else {
            errorText = "Choose the photos too, not only the .lp file. Or open a project and load the .lp there."
            return
        }
        guard let p = try? store.create(name: ProjectStore.timestampName("Import"), source: "files") else { return }
        busy = "Importing \(images.count) files…"
        let sorted = images.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let dir = p.framesDir
        let copied: [(String, String)] = await Task.detached {
            var copied: [(String, String)] = []
            for (i, u) in sorted.enumerated() {
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                let name = String(format: "frame_%03d.%@", i, u.pathExtension.isEmpty ? "jpg" : u.pathExtension.lowercased())
                if (try? FileManager.default.copyItem(at: u, to: dir.appendingPathComponent(name))) != nil {
                    copied.append((name, u.lastPathComponent))
                }
            }
            return copied
        }.value
        p.meta.originalNames = Dictionary(copied, uniquingKeysWith: { a, _ in a })
        busy = nil
        finishImport(p, names: copied.map { $0.0 })
        guard let lpURL, !p.meta.frames.isEmpty else { return }
        let scoped = lpURL.startAccessingSecurityScopedResource()
        defer { if scoped { lpURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: lpURL)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw LightPositions.ParseError.empty
            }
            try p.applyLightFile(try LightPositions.parse(text, name: lpURL.lastPathComponent), text: text)
        } catch {
            errorText = "The photos were imported, but the .lp file couldn't be used: \(error.localizedDescription) You can load another .lp in the project."
        }
    }

    /// An RTI in relight's web format (relightCam's own "Share RTI" zip, or relight-cli PTM/HSH output).
    private func importRTI(_ url: URL) async {
        var name = url.deletingPathExtension().lastPathComponent
        if name.hasSuffix(" RTI") { name = String(name.dropLast(4)) }
        guard let p = try? store.create(name: name, source: "rti-import") else { return }
        busy = "Importing RTI…"
        let dest = p.rtiDir
        let result: Result<RelightInfo, Error> = await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return Result { try RTIImport.importRTI(from: url, to: dest) }
        }.value
        busy = nil
        switch result {
        case .success(let info):
            #if DEBUG
            print("[import] \(url.lastPathComponent): \(info.type) \(info.width)×\(info.height), \(info.nplanes) planes → project “\(p.meta.name)”")
            #endif
            p.meta.rti = RTIMeta(basis: info.basis ?? .ptm, width: info.width, height: info.height,
                                 lightsUsed: (info.lights?.count ?? 0) / 3, date: Date(), seconds: 0)
            p.meta.frameWidth = info.width
            p.meta.frameHeight = info.height
            p.meta.pixelSizeMM = info.pixelSizeInMM
            p.save()
            path = [p]
        case .failure(let e):
            #if DEBUG
            print("[import] \(url.lastPathComponent) refused: \(e.localizedDescription)")
            #endif
            store.delete(p)
            errorText = e.localizedDescription
        }
    }

    /// Test hook (launch argument -autorun): demo capture → detect → HSH build → project screen.
    private func autorun(_ kind: SyntheticDataset.Kind) async {
        let source = kind == .tablet ? "demo" : "demo-textile"
        if let done = store.projects.first(where: { $0.meta.source == source && $0.hasRTI }) { path = [done]; return }
        await makeDemo(kind)
        guard let p = path.first, let sphere = p.meta.sphere else { return }
        busy = "Autorun: detecting lights…"
        let urls = p.frameURLs, fw = p.meta.frameWidth, fh = p.meta.frameHeight, out = p.rtiDir
        let hs = await Task.detached { LightDetector.detectAll(frames: urls, sphere: sphere, frameWidth: fw, frameHeight: fh) }.value
        p.meta.highlights = hs
        p.save()
        busy = "Autorun: building HSH…"
        let idx = p.usableIndices
        let frames = idx.map { urls[$0] }, lights = idx.map { hs[$0].dir }
        let pixelSize: (Int) -> Double? = { [p] w in p.rtiPixelSizeMM(rtiWidth: w) }
        if let r = try? await Task.detached(operation: {
            try RTIBuilder.build(frames: frames, lights: lights, basis: .hsh, maxSide: 1536, output: out, pixelSizeMM: pixelSize) { _, _ in }
        }).value {
            p.meta.rti = RTIMeta(basis: .hsh, width: r.width, height: r.height, lightsUsed: r.lightsUsed, date: Date(), seconds: r.seconds,
                                 light: "The light was even already.")
            p.save()
            if kind == .textile { DemoMask.write(for: p) }
        }
        busy = nil
        path = []
        path = [p]
    }

    private func makeDemo(_ kind: SyntheticDataset.Kind) async {
        let isTablet = kind == .tablet
        guard let p = try? store.create(name: isTablet ? "Demo tablet" : "Demo silk lampas", source: isTablet ? "demo" : "demo-textile") else { return }
        busy = "Rendering demo capture…"
        let dir = p.framesDir
        do {
            let r = try await Task.detached(priority: .userInitiated) { try SyntheticDataset.generate(into: dir, kind: kind) }.value
            if !isTablet { p.meta.sphereDiameterMM = 40 }
            p.meta.frames = r.files
            p.meta.frameWidth = r.width
            p.meta.frameHeight = r.height
            // start slightly off so there is something to adjust
            p.meta.sphere = SphereCircle(cx: r.sphere.cx + 6, cy: r.sphere.cy - 4, r: r.sphere.r * 0.97)
            p.save()
            busy = nil
            path = [p]
        } catch {
            busy = nil
            store.delete(p)
            errorText = error.localizedDescription
        }
    }
}

struct ProjectRow: View {
    let project: Project
    var body: some View {
        HStack(spacing: 14) {
            FrameThumb(url: project.thumbnailURL).frame(width: 104, height: 78)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.meta.name).font(.inter(.body, .semibold)).foregroundStyle(Look.ink).lineLimit(2)
                Text(status).font(.inter(.caption)).foregroundStyle(Look.dim)
            }
            Spacer(minLength: 0)
            if project.lightsAreCurrent {
                LightPlan(directions: project.lightDirections, grey: Set(project.meta.excluded)).frame(width: 46, height: 46)
            }
        }
    }
    private var status: String {
        if project.isImportedRTI, let r = project.meta.rti {
            return "Imported RTI, \(r.basis.rawValue.uppercased()), \(r.width) × \(r.height)"
        }
        if project.isJoined, let r = project.meta.rti {
            return "\(project.meta.joined?.count ?? 0) scans joined, \(r.basis.rawValue.uppercased()), \(r.width) × \(r.height)"
        }
        if project.isWhiteSheet { return "White sheet, \(project.meta.frames.count) photos" }
        var parts = ["\(project.meta.frames.count) photos"]
        if project.lightsAreCurrent { parts.append("\(project.usableIndices.count) lights") }
        if let r = project.meta.rti { parts.append("\(r.basis.rawValue.uppercased()) ready") }
        return parts.joined(separator: ", ")
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    /// test hook -open-credits
    @State private var openCredits = ProcessInfo.processInfo.arguments.contains("-open-credits")
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Page(over: "Guide", title: "How it works", sub: "From photos with a moving light to a textile you can relight.") {
                VStack(alignment: .leading, spacing: 0) {
                    part("What you need") {
                        Label("The iPhone on a tripod or copy stand, aimed at the object. It must not move.", systemImage: "camera.metering.center.weighted")
                        Label("A shiny black sphere next to the object, in the same plane (a ball bearing, a black glass marble or a snooker ball).", systemImage: "circle.fill")
                        Label("A separate hand-held light: a torch, an LED panel or a second phone's flashlight. The iPhone's own flash cannot move, so it won't work.", systemImage: "flashlight.on.fill")
                        Label("A dark room.", systemImage: "moon.fill")
                    }
                    Step(number: 1, title: "Frame and lock", stage: .now) {
                        Text("Frame the object and the sphere (pinch to zoom), tap to focus or set it with the slider's ◎ mode, set the brightness with the light on, then tap Lock.")
                    }
                    Step(number: 2, title: "Start the photos", stage: .now) {
                        Text("Tap the settings button left of the red button, choose Manual and a time between photos (2 s is a good start). Press the red button: after the start timer the app takes a photo at every click.")
                    }
                    Step(number: 3, title: "Move the light", stage: .now) {
                        Text("Between clicks, move the light to a new spot. Keep it at the same distance (roughly 3–4× the object size). Go all the way around at several heights, from low raking light (about 15°) to high (about 75°). 30–60 photos is plenty.")
                    }
                    part("Light dome (optional)") {
                        LightPlan(directions: DomePlan.lights, highlight: 0)
                            .frame(width: 200, height: 200).frame(maxWidth: .infinity)
                        Text("The capture screen is set to the UA dome. Connect the dome's Arduino with a USB cable, frame with the framing LED on and press the red button. The start timer gives you 5 to 20 seconds to lay a cloth over the dome. Then relightCam lights each LED in turn and takes one photo per LED. The dome's light positions (a relight .lp file, the UAntwerpen 60-LED textile dome by default) give every photo its light direction, so no sphere is needed.")
                    }
                    part("Cloth larger than the dome") {
                        Text("Scan one piece, then tap Scan the next piece on its page. The camera shows the last piece faintly where it should go: slide the cloth until it roughly covers it. The pieces must share about a third of the picture, and the cloth must lie flat. When all pieces are scanned, tap Join.")
                    }
                    part("Even light") {
                        Text("LEDs in a small dome light one side of the cloth more than the other. The app evens this out in every RTI, worked out from the photos. It does so more precisely when you scan a plain, matt white sheet once with the same zoom: Scan a white sheet, on the page of a scan.")
                    }
                    part("Calibration pallet (optional)") {
                        Text("The pallet gives the RTI its real size and corrected colours. Push it into the dome and scan it once. In the project, tap Mark the pallet, put L and R on the two checkered corners (50 mm apart) and tap Read pallet.")
                        Text("Colours need a reference: import the measured values of the card (CIELAB, D50, 2°) as a .csv, or use one scan as the reference for the others. The second makes scans comparable, but says nothing about absolute colour.")
                        Text("Then take the pallet out. Next scans can use the same calibration as long as the zoom and the height of the phone stay the same.")
                    }
                    part("Process") {
                        Text("Mark the sphere, detect the lights, build the RTI, then explore it: drag to move the light, or switch on Tilt and tilt the phone.")
                        Text("For the highest quality, export the photos with the .lp file and process them in RelightLab on a desktop.")
                        Text("RTIs made elsewhere can be imported (import menu › Import an RTI): relight's web format as a zip or folder, PTM or HSH, such as relightCam's own exports.")
                    }
                    part("About") {
                        Image("UAntwerpenLogo").resizable().scaledToFit().frame(height: 48)
                            .accessibilityLabel("University of Antwerp")
                        Text("relightCam is developed at the University of Antwerp. It reimplements the capture-to-RTI pipeline of relight (CNR-ISTI Visual Computing Lab) natively for iOS: the same highlight detection, PTM/HSH bases and web format.")
                        NavigationLink { CreditsView() } label: { Label("Credits and licenses", systemImage: "doc.text") }
                            .buttonStyle(.box).id("credits")
                    }
                }
                .font(.inter(.subheadline)).foregroundStyle(Look.dim)
                .labelStyle(BlueIcon())
            }
            .onAppear {
                // test hook -scroll-help
                if ProcessInfo.processInfo.arguments.contains("-scroll-help") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo("credits", anchor: .bottom) }
                }
            }
            }
            .navigationDestination(isPresented: $openCredits) { CreditsView() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func part<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        Step(title: title, stage: .now) { content().fixedSize(horizontal: false, vertical: true) }
    }
}
