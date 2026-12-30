import Foundation
import Observation

struct RTIMeta: Codable, Equatable {
    var basis: RTIBasis
    var width: Int
    var height: Int
    var lightsUsed: Int
    var date: Date
    var seconds: Double
    /// name of the card reference the colours were corrected with
    var colour: String?
    /// how the light was evened out (nil: built before the app did that)
    var light: String?
}

/// For a cloth that is larger than the dome: this scan was laid against another one.
struct PieceLink: Codable, Equatable {
    /// the way the cloth was moved after the scan before
    enum Moved: String, Codable, CaseIterable, Identifiable {
        case left, right, up, down
        var id: String { rawValue }
    }
    /// folder name of the scan before this one
    var scan: String
    var moved: Moved = .left

    /// The middle 80 % of a photo is used, and neighbours share about a third of that.
    static let step = 0.56

    /// Where this scan lies in the photo of the one before, in photo widths (y down). `ratio`: height / width.
    func shift(ratio: Double) -> SIMD2<Double> {
        switch moved {
        case .left: return SIMD2(Self.step, 0)
        case .right: return SIMD2(-Self.step, 0)
        case .up: return SIMD2(0, Self.step * ratio)
        case .down: return SIMD2(0, -Self.step * ratio)
        }
    }
}

struct ProjectMeta: Codable {
    var name: String
    var created: Date
    var source: String = "camera"
    var frames: [String] = []
    var frameWidth: Int = 0
    var frameHeight: Int = 0
    var sphere: SphereCircle?
    var highlights: [Highlight]?
    var excluded: [Int] = []
    var compositeCount: Int?
    var rti: RTIMeta?
    /// real diameter of the reflective sphere: gives the RTI its real size (mm per pixel)
    var sphereDiameterMM: Double?
    /// scale and colour from the calibration pallet
    var pallet: PalletCalibration?
    /// camera settings of the first photo taken with the app
    var setup: CaptureSetup?
    /// 3D cloth viewer settings, so a sample opens the same way next time
    var cloth: ClothSettings?
    /// light dome captures: the LED (0-based, = MIDI note) that lit each frame, by file name
    var leds: [String: Int]?
    /// name of the dome light file the light directions came from (nil when they came from the sphere)
    var lightsFrom: String?
    /// imported RTI: real size, mm per pixel (from its info.json)
    var pixelSizeMM: Double?
    /// photos imported from Files: the file name each photo had before import, by its name in the project
    var originalNames: [String: String]?
    /// a scan of a plain white sheet, which shows how each LED lights the picture
    var white: Bool?
    /// this scan is the next piece of a cloth that is larger than the dome
    var follows: PieceLink?
    /// zoom and white balance to take over, so that this scan matches the one it belongs to
    var like: CaptureSetup?
    /// joined RTI: the names of its scans
    var joined: [String]?
}

/// One capture session = one folder in Documents/Projects (visible in the Files app).
@Observable
final class Project: Identifiable, Hashable {
    let url: URL
    var meta: ProjectMeta
    var id: URL { url }

    init(url: URL, meta: ProjectMeta) {
        self.url = url
        self.meta = meta
    }

    static func == (a: Project, b: Project) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }

    var framesDir: URL { url.appendingPathComponent("frames", isDirectory: true) }
    var rtiDir: URL { url.appendingPathComponent("rti", isDirectory: true) }
    var compositeURL: URL { url.appendingPathComponent("composite.jpg") }
    var frameURLs: [URL] { meta.frames.map { framesDir.appendingPathComponent($0) } }

    var hasRTI: Bool {
        meta.rti != nil && FileManager.default.fileExists(atPath: rtiDir.appendingPathComponent("info.json").path)
    }

    /// Frames with a detected highlight that the user did not exclude.
    var usableIndices: [Int] {
        guard let hs = meta.highlights, hs.count == meta.frames.count else { return [] }
        let ex = Set(meta.excluded)
        return hs.indices.filter { hs[$0].valid && !ex.contains($0) }
    }

    /// an RTI imported from a relight web-format zip or folder (no photos)
    var isImportedRTI: Bool { meta.source == "rti-import" }

    /// an RTI made from several scans of one cloth
    var isJoined: Bool { meta.source == "joined" }

    /// an RTI without photos of its own
    var isRTIOnly: Bool { isImportedRTI || isJoined }

    var isWhiteSheet: Bool { meta.white == true }

    /// folder name, which stays the same when the scan is renamed
    var folder: String { url.lastPathComponent }

    /// first photo, or for an imported RTI its first plane (the constant term, which looks like the plain image)
    var thumbnailURL: URL? {
        if let f = frameURLs.first { return f }
        return ["jpg", "png"].map { rtiDir.appendingPathComponent("plane_0.\($0)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    var lightsAreCurrent: Bool {
        meta.highlights?.count == meta.frames.count && (meta.sphere != nil || meta.lightsFrom != nil)
    }

    /// Light dome: gives every photo that has an LED the direction of that LED. Photos without one keep
    /// their earlier direction, or none. Returns how many photos got a direction from the dome.
    @discardableResult
    func applyDomeLights(source: String, direction: (Int) -> [Double]?) -> Int {
        guard let leds = meta.leds else { return 0 }
        let old = meta.highlights ?? []
        var hs: [Highlight] = []
        var n = 0
        for (i, f) in meta.frames.enumerated() {
            if let led = leds[f], let d = direction(led) {
                hs.append(Highlight(x: 0, y: 0, valid: true, dir: d))
                n += 1
            } else if i < old.count {
                hs.append(old[i])
            } else {
                hs.append(Highlight(x: 0, y: 0, valid: false, dir: [0, 0, 1]))
            }
        }
        guard n > 0 else { return 0 }
        meta.highlights = hs
        meta.lightsFrom = source
        save()
        return n
    }

    /// The project's .lp copy, kept when light directions come from an imported light file.
    var lightFileURL: URL { url.appendingPathComponent("lights.lp") }

    /// Light directions from a relight .lp file, after the capture (photos from another dome or camera).
    /// Matches by image name when it can, otherwise line n = photo n (see LightFileMatch). Photos the file
    /// has no light for are marked unusable. Keeps a copy of the file in the project when `text` is given.
    @discardableResult
    func applyLightFile(_ lights: LightPositions, text: String? = nil) throws -> LightFileMatch.Result {
        let names = meta.frames.map { meta.originalNames?[$0] ?? $0 }
        let r = try LightFileMatch.match(lights, photoNames: names)
        meta.highlights = r.directions.map { d in
            d.map { Highlight(x: 0, y: 0, valid: true, dir: $0) } ?? Highlight(x: 0, y: 0, valid: false, dir: [0, 0, 1])
        }
        meta.lightsFrom = lights.name
        if let text { try? text.write(to: lightFileURL, atomically: true, encoding: .utf8) }
        save()
        return r
    }

    /// mm per pixel of the RTI (from the sphere diameter), for relight's pixelSizeInMM.
    /// With a calibration pallet its marks are used instead.
    func rtiPixelSizeMM(rtiWidth: Int) -> Double? {
        guard let mm = framePixelSizeMM, rtiWidth > 0 else { return nil }
        return mm * Double(meta.frameWidth) / Double(rtiWidth)
    }

    /// mm per pixel of the full-size photos: from the marks on the calibration pallet, or else the sphere diameter
    var framePixelSizeMM: Double? {
        if let p = meta.pallet, p.mmPerPixel > 0 { return p.mmPerPixel }
        guard let d = meta.sphereDiameterMM, d > 0, let s = meta.sphere, s.r > 0 else { return nil }
        return d / (2 * s.r)
    }

    /// Takes over the calibration of a scan with the pallet in view, for a scan without it: the scale when photo
    /// size and zoom are the same, the colours only when the white balance is too. False when nothing can be used.
    func takePallet(from other: Project) -> Bool {
        guard var c = other.meta.pallet, let mine = meta.setup, let theirs = other.meta.setup, mine.sameScale(as: theirs) else { return false }
        if !mine.sameColour(as: theirs) { c.fit = nil; c.reference = nil; c.observed = [] }
        c.takenFrom = other.meta.name
        c.date = Date()
        meta.pallet = c
        save()
        return true
    }

    /// The photo of each LED (0-based), for scans with the dome.
    var photosByLED: [Int: URL] {
        var o: [Int: URL] = [:]
        for f in meta.frames { if let led = meta.leds?[f] { o[led] = framesDir.appendingPathComponent(f) } }
        return o
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(meta) {
            try? data.write(to: url.appendingPathComponent("project.json"), options: .atomic)
        }
    }

    func appendFrame(_ name: String, width: Int, height: Int) {
        meta.frames.append(name)
        if meta.frameWidth == 0 { meta.frameWidth = width; meta.frameHeight = height }
        save()
    }

    /// First free frame index, so "add more photos" never overwrites.
    func nextFrameIndex() -> Int {
        var i = meta.frames.count
        while FileManager.default.fileExists(atPath: framesDir.appendingPathComponent(String(format: "frame_%03d.jpg", i)).path) { i += 1 }
        return i
    }

    static func load(_ url: URL) -> Project? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("project.json")) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let meta = try? dec.decode(ProjectMeta.self, from: data) else { return nil }
        return Project(url: url, meta: meta)
    }
}

@Observable
final class ProjectStore {
    var projects: [Project] = []
    let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        projects = dirs.compactMap(Project.load).sorted { $0.meta.created > $1.meta.created }
    }

    func create(name: String, source: String) throws -> Project {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        var url = root.appendingPathComponent(safe, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(safe) \(n)", isDirectory: true); n += 1
        }
        try FileManager.default.createDirectory(at: url.appendingPathComponent("frames"), withIntermediateDirectories: true)
        let p = Project(url: url, meta: ProjectMeta(name: name, created: Date(), source: source))
        p.save()
        projects.insert(p, at: 0)
        return p
    }

    func delete(_ p: Project) {
        try? FileManager.default.removeItem(at: p.url)
        projects.removeAll { $0.url == p.url }
    }

    /// The newest scan of a white sheet that fits this scan: same zoom, and all the LEDs that this scan used.
    func whiteSheet(for p: Project) -> Project? {
        guard let mine = p.meta.setup, let leds = p.meta.leds else { return nil }
        let need = Set(p.usableIndices.compactMap { leds[p.meta.frames[$0]] })
        guard need.count > 0, p.usableIndices.allSatisfy({ leds[p.meta.frames[$0]] != nil }) else { return nil }
        return projects.first { w in
            guard w.isWhiteSheet, let s = w.meta.setup, s.sameScale(as: mine), let have = w.meta.leds?.values else { return false }
            return need.isSubset(of: have)
        }
    }

    /// All scans of the cloth that `p` is a piece of, the first one in front, with the scan that each was laid against.
    func pieces(of p: Project) -> [(scan: Project, previous: Int?)] {
        var first = p, seen: Set<String> = [p.folder]
        while let l = first.meta.follows, !seen.contains(l.scan), let q = projects.first(where: { $0.folder == l.scan }) {
            seen.insert(l.scan)
            first = q
        }
        var out: [(scan: Project, previous: Int?)] = [(first, nil)], i = 0
        while i < out.count {
            let next = projects.filter { $0.meta.follows?.scan == out[i].scan.folder && !$0.meta.frames.isEmpty }.sorted { $0.meta.created < $1.meta.created }
            for q in next where !out.contains(where: { $0.scan == q }) { out.append((q, i)) }
            i += 1
        }
        return out
    }

    static func timestampName(_ prefix: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return "\(prefix) \(f.string(from: Date()))"
    }
}
