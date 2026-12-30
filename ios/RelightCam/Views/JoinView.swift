import SwiftUI

/// Joins the scans of a cloth that is larger than the dome into one RTI.
struct JoinView: View {
    let start: Project
    var open: (Project) -> Void = { _ in }
    @Environment(ProjectStore.self) private var store
    @State private var basis: RTIBasis = .hsh
    @State private var part = 80
    @State private var joining = false
    @State private var progress = 0.0
    @State private var status = ""
    @State private var problem: String?

    var body: some View {
        let pieces = store.pieces(of: start)
        Page(over: pieces[0].scan.meta.name, title: "Join scans",
             sub: "The app looks for the edge of each scan in the one before it, bends the cloth back where it stretched, and makes one RTI.") {
            VStack(spacing: 0) {
                ForEach(pieces.indices, id: \.self) { i in row(i + 1, pieces[i].scan) }
            }
            VStack(alignment: .leading, spacing: 12) {
                MenuField(title: "Part of each photo", value: "Middle \(part) %", selection: $part) {
                    ForEach([95, 90, 80, 70, 60], id: \.self) { Text(verbatim: "Middle \($0) %").tag($0) }
                }
                MenuField(title: "Basis", value: basis.title, selection: $basis) {
                    ForEach(RTIBasis.allCases) { Text($0.title).tag($0) }
                }
                Text("Choose a smaller part when the inside of the dome is visible at the edge of the photos.").hint()
            }
            if let problem { Warning(problem) }
            if joining {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: progress)
                    Text(status).hint()
                    Text("Keep the app open. This can take a few minutes.").hint()
                }
            } else {
                Button { Task { await join(pieces) } } label: { Label("Join \(pieces.count) scans", systemImage: "rectangle.split.3x1") }
                    .buttonStyle(BoxButton(main: true)).disabled(pieces.count < 2)
            }
        }
        .navigationBarBackButtonHidden(joining)
    }

    private func row(_ n: Int, _ p: Project) -> some View {
        HStack(spacing: 14) {
            Text("\(n)").font(.inter(.title2, .thin)).monospacedDigit().foregroundStyle(Look.strong).frame(width: 26, alignment: .leading)
            FrameThumb(url: p.thumbnailURL).frame(width: 76, height: 57)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.meta.name).font(.inter(.subheadline, .medium)).foregroundStyle(Look.ink).lineLimit(2)
                Text(detail(p)).font(.inter(.caption)).foregroundStyle(Look.dim)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func detail(_ p: Project) -> String {
        guard let l = p.meta.follows else { return "\(p.meta.frames.count) photos" }
        return "\(p.meta.frames.count) photos, cloth moved \(l.moved.rawValue)"
    }

    private func join(_ pieces: [(scan: Project, previous: Int?)]) async {
        problem = nil
        // what each scan brings along; the work itself happens outside the main thread
        struct Input { var scan: ScanJoin.Scan; var white: [URL]? }
        let colours = pieces.allSatisfy { $0.scan.meta.pallet?.fit != nil }
        var input: [Input] = []
        for (p, previous) in pieces {
            let idx = p.usableIndices
            guard let hs = p.meta.highlights, idx.count >= basis.nCoeffs + 2 else {
                problem = "“\(p.meta.name)” has too few photos with a light direction. Open it and finish step 1, or scan it again."
                return
            }
            if let a = pieces[0].scan.meta.setup, let b = p.meta.setup, !a.sameScale(as: b) {
                problem = ScanJoin.JoinError.differentPhotos(p.meta.name).localizedDescription
                return
            }
            let ratio = Double(p.meta.frameHeight) / Double(max(1, p.meta.frameWidth))
            input.append(Input(scan: ScanJoin.Scan(name: p.meta.name, frames: idx.map { p.frameURLs[$0] }, lights: idx.map { hs[$0].dir },
                                                   colour: colours ? p.meta.pallet?.fit : nil, previous: previous,
                                                   expected: p.meta.follows?.shift(ratio: ratio) ?? SIMD2(0, 0)),
                               white: p.whitePhotos(from: store.whiteSheet(for: p))))
        }
        let first = pieces[0].scan, b = basis, used = Double(part) / 100, all = input
        let photoMM = first.framePixelSizeMM.map { $0 * Double(first.meta.frameWidth) }
        guard let result = try? store.create(name: "\(first.meta.name), joined", source: "joined") else { problem = "Can't make a new project."; return }
        let out = result.rtiDir
        joining = true
        progress = 0
        status = "Evening out the light"
        UIApplication.shared.isIdleTimerDisabled = true
        defer { joining = false; UIApplication.shared.isIdleTimerDisabled = false }
        do {
            let (r, note) = try await Task.detached(priority: .userInitiated) {
                var scans: [ScanJoin.Scan] = [], notes: [String] = []
                for i in all {
                    var s = i.scan
                    let light = LightField.best(s.frames, lights: s.lights, white: i.white)
                    s.light = light.field
                    scans.append(s)
                    if !notes.contains(light.note) { notes.append(light.note) }
                }
                let r = try ScanJoin.join(scans, basis: b, used: used, pieceSide: 1536, pixelSizeMM: { scale in photoMM.map { $0 / scale } }, output: out) { p, s in
                    Task { @MainActor in progress = p; status = s }
                }
                return (r, notes.joined(separator: " "))
            }.value
            result.meta.rti = RTIMeta(basis: b, width: r.width, height: r.height, lightsUsed: r.lightsUsed, date: Date(), seconds: r.seconds,
                                      colour: colours ? first.meta.pallet?.reference?.name : nil, light: note)
            result.meta.frameWidth = r.width
            result.meta.frameHeight = r.height
            result.meta.pixelSizeMM = photoMM.map { $0 / r.scale }
            result.meta.joined = pieces.map { $0.scan.meta.name }
            result.save()
            open(result)
        } catch {
            store.delete(result)
            problem = error.localizedDescription
        }
    }
}

extension Project {
    /// The photos of a white sheet under the same LEDs as the photos that this scan's RTI uses, in the same order.
    func whitePhotos(from sheet: Project?) -> [URL]? {
        guard let by = sheet?.photosByLED, let leds = meta.leds else { return nil }
        let urls = usableIndices.compactMap { leds[meta.frames[$0]].flatMap { by[$0] } }
        return urls.count == usableIndices.count ? urls : nil
    }
}
