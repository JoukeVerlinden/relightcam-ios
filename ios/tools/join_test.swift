// Light correction and joining of scans, on made-up photos of a cloth under the 60-LED dome: a small dome lights the
// photo unevenly, the cloth is moved, turned a little and stretched between scans.
//   mkdir -p /tmp/jn && cp tools/join_test.swift /tmp/jn/main.swift &&
//   swiftc -O RelightCam/Core/*.swift RelightCam/Cloth/*.swift /tmp/jn/main.swift -o /tmp/jn/test && /tmp/jn/test RelightCam/Capture/DomeDefault.lp.txt /tmp/jn/out
import Foundation
import CoreGraphics

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}
func f(_ v: Double, _ d: Int = 2) -> String { String(format: "%.\(d)f", v) }

let lp = try String(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), encoding: .utf8)
let out = URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "/tmp/join-test")
try? FileManager.default.removeItem(at: out)
let leds = try LightPositions.parse(lp, name: "dome").directions

// photo: 200 mm wide, held upright; dome: LEDs 175 mm from its centre, which is 38 mm above the cloth
let W = 576, H = 768, mm = 200.0 / Double(W), R = 175.0, up = 38.0

struct Noise {
    var s: UInt64
    mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double((s >> 33) & 0xffffff) / Double(0xffffff) * 2 - 1 }
}

/// a cloth of 640 × 490 mm: brightness and slope at every 0.35 mm
final class Cloth {
    let w = 1840, h = 1410
    var albedo: [Float], nx: [Float], ny: [Float]
    enum Kind: String { case motif, repeating, plain }

    init(_ kind: Kind, seed: UInt64) {
        var r = Noise(s: seed)
        let n = w * h, w = self.w, h = self.h
        albedo = [Float](repeating: 0, count: n); nx = albedo; ny = albedo
        func field(_ radius: Int, _ amount: Float, alongX: Int? = nil) -> [Float] {
            var v = (0..<n).map { _ in Float(r.next()) }
            v = ScanJoin.blur(v, w, h, radius: radius)
            let sd = (v.reduce(0) { $0 + $1 * $1 } / Float(n)).squareRoot()
            return v.map { $0 / sd * amount }
        }
        // yarns 1.4 mm apart, not quite straight and not all as bright
        let wx = field(24, 0.25), wy = field(24, 0.25), uneven = field(5, 0.05), shape = field(36, 1)
        var warp = (0..<w).map { _ in Float(r.next()) * 0.09 }, weft = (0..<h).map { _ in Float(r.next()) * 0.09 }
        for i in stride(from: 0, to: w - 3, by: 4) { for k in 1..<4 { warp[i + k] = warp[i] } }
        for i in stride(from: 0, to: h - 3, by: 4) { for k in 1..<4 { weft[i + k] = weft[i] } }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, X = Float(Double(x) * mm), Y = Float(Double(y) * mm)
                let a = 2 * Float.pi * (X + wx[i]) / 1.4, b = 2 * Float.pi * (Y + wy[i]) / 1.4
                nx[i] = 0.22 * cos(a) * sin(b); ny[i] = 0.22 * sin(a) * cos(b)
                var dark: Float = 0
                switch kind {
                case .motif: dark = shape[i] > 0.3 ? 1 : 0
                case .repeating: dark = sin(2 * Float.pi * X / 30) * sin(2 * Float.pi * Y / 30) > 0.3 ? 1 : 0
                case .plain: break
                }
                albedo[i] = max(0.03, 0.42 * (1 + warp[x] + weft[y] + uneven[i]) * (1 - 0.45 * dark))
            }
        }
    }

    /// place of photo pixel (x, y) on the cloth, in cloth pixels
    struct Pose { var x: Double, y: Double, angle: Double, stretch: Double }

    func at(_ p: Pose, _ x: Double, _ y: Double) -> (Double, Double) {
        let u = x - Double(W) / 2, v = y - Double(H) / 2
        let sx = p.stretch / mm * sin(v / 130 + p.x), sy = p.stretch / mm * cos(u / 110 + p.y)
        return (p.x + cos(p.angle) * u - sin(p.angle) * v + sx, p.y + sin(p.angle) * u + cos(p.angle) * v + sy)
    }

    /// one photo per LED. `white`: a sheet of paper instead of the cloth
    func scan(_ p: Pose, into dir: URL, seed: UInt64, white: Bool = false, exposure: Double = 1) throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var A = [Float](repeating: 0.8, count: W * H), X = [Float](repeating: 0, count: W * H), Y = X
        if !white {
            let c = Float(cos(p.angle)), s = Float(sin(p.angle))
            for y in 0..<H {
                for x in 0..<W {
                    let (gx, gy) = at(p, Double(x) + 0.5, Double(y) + 0.5)
                    let px = Float(gx - 0.5), py = Float(gy - 0.5), ix = Int(px), iy = Int(py), tx = px - Float(ix), ty = py - Float(iy), k = iy * w + ix, i = y * W + x
                    func mix(_ v: [Float]) -> Float { (v[k] * (1 - tx) + v[k + 1] * tx) * (1 - ty) + (v[k + w] * (1 - tx) + v[k + w + 1] * tx) * ty }
                    A[i] = mix(albedo)
                    let a = mix(nx), b = mix(ny)
                    X[i] = c * a + s * b; Y[i] = -(-s * a + c * b)   // slope in the photo, y up
                }
            }
        }
        let table = (0...4096).map { UInt8((min(1, max(0, ColorMath.encode(Double($0) / 4096))) * 255).rounded()) }
        var urls = [URL](repeating: dir, count: leds.count)
        DispatchQueue.concurrentPerform(iterations: leds.count) { n in
            var noise = Noise(s: seed &+ UInt64(n) &* 977)
            let d = leds[n]
            // distance along d from the cloth to the sphere that holds the LEDs
            let r = up * d[2] + (R * R - up * up * (1 - d[2] * d[2])).squareRoot()
            let L = (Float(d[0] * r), Float(d[1] * r), Float(d[2] * r))
            var px = [UInt8](repeating: 255, count: W * H * 4)
            for y in 0..<H {
                for x in 0..<W {
                    let i = y * W + x
                    let vx = L.0 - Float((Double(x) + 0.5 - Double(W) / 2) * mm), vy = L.1 + Float((Double(y) + 0.5 - Double(H) / 2) * mm), vz = L.2
                    let q = vx * vx + vy * vy + vz * vz, dist = q.squareRoot()
                    let facing = max(0, (vx * L.0 + vy * L.1 + vz * (L.2 - Float(up))) / dist / Float(R))
                    let len = (1 + X[i] * X[i] + Y[i] * Y[i]).squareRoot()
                    let shade = max(0, (X[i] * vx + Y[i] * vy + vz) / dist / len)
                    let v = A[i] * shade * facing * Float(R * R) / q * Float(exposure) * (white ? 0.55 : 1) + Float(noise.next()) * 0.003
                    let b = table[Int(max(0, min(1, v)) * 4096)]
                    px[i * 4] = b; px[i * 4 + 1] = UInt8(Double(b) * 0.94); px[i * 4 + 2] = UInt8(Double(b) * 0.85)
                }
            }
            urls[n] = dir.appendingPathComponent(String(format: "frame_%03d.jpg", n))
            try? ImageUtils.write(ImageUtils.makeImage(rgba: px, width: W, height: H)!, to: urls[n], quality: 0.93)
        }
        return urls
    }
}

// --- directions of a turned scan
do {
    let p = ScanJoin.Pose(angle: 0.3, x: 0.2, y: -0.1), l = [0.5, 0.3, (1 - 0.34).squareRoot()]
    let v = ScanJoin.Pose.turn(SIMD2(l[0], -l[1]), -p.angle), t = ScanJoin.turned([l], p.angle)[0]
    check(abs(v.x - t[0]) < 1e-9 && abs(-v.y - t[1]) < 1e-9, "lights turn along with a turned scan")
    let q = ScanJoin.Pose(angle: -0.1, x: 0.4, y: 0.3), back = p.placing(p.relative(q))
    check(abs(back.x - q.x) + abs(back.y - q.y) + abs(back.angle - q.angle) < 1e-9, "relative and placing are each other's inverse")
}

// --- even light
var t0 = Date()
let motif = Cloth(.motif, seed: 5)
let sheet = try motif.scan(.init(x: 900, y: 600, angle: 0, stretch: 0), into: out.appendingPathComponent("white"), seed: 1, white: true)
let first = Cloth.Pose(x: 420, y: 420, angle: 0.01, stretch: 0.3), second = Cloth.Pose(x: 420 + 0.56 * Double(W) + 12, y: 432, angle: -0.03, stretch: 0.3)
let scanA = try motif.scan(first, into: out.appendingPathComponent("a"), seed: 2), scanB = try motif.scan(second, into: out.appendingPathComponent("b"), seed: 3, exposure: 0.8)
print("photos made in \(f(-t0.timeIntervalSinceNow, 1)) s")

/// how uneven a white sheet still is with this correction: spread within a photo
func unevenness(_ l: LightField?) -> Double {
    var t = 0.0
    for (k, u) in sheet.enumerated() where k % 6 == 0 {
        let cols = l?.cols ?? 36, rows = l?.rows ?? 48
        let e = LightField.brightness(of: u, cols: cols, rows: rows)!
        let gain: [Float] = l?.gain[k] ?? [Float](repeating: 1, count: e.count)
        let v: [Double] = e.indices.map { Double(e[$0] * gain[$0]) }
        let m = v.reduce(0, +) / Double(v.count)
        t += (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot() / m / 10
    }
    return t
}
t0 = Date()
let white = try LightField.fromWhite(sheet, lights: leds)
let before = unevenness(nil), withSheet = unevenness(white)
check(before > 0.3, "without correction the light is uneven (\(f(before * 100, 0)) %)")
check(withSheet < 0.03, "with a white sheet \(f(withSheet * 100, 1)) % is left")
let own = LightField.estimate(scanA, lights: leds)
let left = own.map { unevenness($0) } ?? 1
check(own?.source == .photos && left < 0.06, "from the photos of the cloth alone \(f(left * 100, 1)) % is left")
print("light in \(f(-t0.timeIntervalSinceNow, 1)) s")

// --- joining
let step = SIMD2(0.56, 0.0)
func scans(_ a: [URL], _ b: [URL], _ light: (([URL]) -> LightField?)) -> [ScanJoin.Scan] {
    [.init(name: "A", frames: a, lights: leds, light: light(a)), .init(name: "B", frames: b, lights: leds, light: light(b), previous: 0, expected: step)]
}
/// distance in mm between where the join puts points of the cloth in both scans, as the cloth really lay
func error(_ m: ScanJoin.Match, _ a: Cloth.Pose, _ b: Cloth.Pose, _ c: Cloth) -> Double {
    let e = zip(m.pa, m.pb).map { p, q -> Double in
        let u = c.at(a, p.x * Double(W) + Double(W) / 2, p.y * Double(W) + Double(H) / 2), v = c.at(b, q.x * Double(W) + Double(W) / 2, q.y * Double(W) + Double(H) / 2)
        return hypot(u.0 - v.0, u.1 - v.1) * mm
    }.sorted()
    return e[e.count * 9 / 10]
}
for (kind, seed) in [(Cloth.Kind.repeating, UInt64(11)), (.plain, 12)] {
    let c = Cloth(kind, seed: seed)
    let a = try c.scan(first, into: out.appendingPathComponent("\(kind)-a"), seed: 4), b = try c.scan(second, into: out.appendingPathComponent("\(kind)-b"), seed: 5)
    let s = scans(a, b) { LightField.estimate($0, lights: leds) }
    let maps = try s.map { try ScanJoin.map(of: $0) }
    t0 = Date()
    if let r = try? ScanJoin.place(maps, s, used: 0.8) {
        let e = error(r.matches[0], first, second, c)
        check(e < 0.35, "\(kind) cloth: 90 % of \(r.matches[0].pa.count) points within \(f(e)) mm (\(f(-t0.timeIntervalSinceNow, 1)) s)")
    } else { check(false, "\(kind) cloth: no fit") }
    try? FileManager.default.removeItem(at: a[0].deletingLastPathComponent()); try? FileManager.default.removeItem(at: b[0].deletingLastPathComponent())
    if kind == .plain {
        // another piece of cloth must be refused
        let wrong = [maps[0], try ScanJoin.map(of: .init(name: "C", frames: scanB, lights: leds, light: LightField.estimate(scanB, lights: leds)))]
        check((try? ScanJoin.place(wrong, s, used: 0.8)) == nil, "a scan of something else is refused")
    }
}

t0 = Date()
let pair = scans(scanA, scanB) { LightField.estimate($0, lights: leds) }
let rti = out.appendingPathComponent("rti")
let result = try ScanJoin.join(pair, basis: .hsh, used: 0.8, pieceSide: 768, pixelSizeMM: { 200 / $0 }, output: rti) { _, _ in }
print("joined in \(f(-t0.timeIntervalSinceNow, 1)) s: \(result.width) × \(result.height), threads \(f(result.error * 200)) mm apart before bending")
let info = try RelightInfo.load(from: rti)
check(info.width == result.width && info.nplanes == 27 && abs(info.pixelSizeInMM! - mm) < 0.002, "relight format with the real size")
check(Double(result.width) > 1.25 * Double(W), "the joined picture is wider than one photo")

// relit from straight above it must look like the cloth, without a step at the border
let weights = RTIBasis.hsh.weights(lx: 0, ly: 0)
var lum = [Double](repeating: 0, count: result.width * result.height)
for j in 0..<9 {
    let px = ImageUtils.rgba(ImageUtils.load(rti.appendingPathComponent("plane_\(j).jpg"))!, width: result.width, height: result.height)
    for i in lum.indices { lum[i] += weights[j] * (Double(px[i * 4 + 1]) / 255 - info.materials[0].bias[3 * j + 1]) * info.materials[0].scale[3 * j + 1] }
}
let maps = try pair.map { try ScanJoin.map(of: $0) }, placed = try ScanJoin.place(maps, pair, used: 0.8)
check(error(placed.matches[0], first, second, motif) < 0.35, "large motif: 90 % of points within \(f(error(placed.matches[0], first, second, motif))) mm")
let L = ScanJoin.layout(placed.poses, ratio: Double(H) / Double(W), used: 0.8, pieceWidth: W, maxPixels: 7_000_000, maxSide: 4096)
var want = lum
for y in 0..<result.height {
    for x in 0..<result.width {
        // the joined picture lies like the first scan
        let q = placed.poses[0].toScan(SIMD2(L.x + (Double(x) + 0.5) / L.scale, L.y + (Double(y) + 0.5) / L.scale))
        let c = motif.at(first, q.x * Double(W) + Double(W) / 2, q.y * Double(W) + Double(H) / 2)
        want[y * result.width + x] = Double(motif.albedo[max(0, min(motif.h - 1, Int(c.1))) * motif.w + max(0, min(motif.w - 1, Int(c.0)))])
    }
}
// columns of cells: measured / real brightness must not change from left to right
let columns = 24, cw = result.width / columns
let ratio = (0..<columns).map { k -> Double in
    var a = 0.0, b = 0.0
    for y in 0..<result.height { for x in (k * cw)..<((k + 1) * cw) { a += ColorMath.decode(max(0, lum[y * result.width + x])); b += want[y * result.width + x] } }
    return a / b
}
var steps = 0.0
for k in 1..<ratio.count {
    let s: Double = abs(ratio[k] / ratio[k - 1] - 1)
    steps = max(steps, s)
}
let range: Double = ratio.max()! / ratio.min()! - 1
check(steps < 0.04 && range < 0.12, "no visible border: largest step \(f(steps * 100, 1)) %, from side to side \(f(range * 100, 1)) %")

// a third piece below the second: the cloth was moved up
let third = Cloth.Pose(x: second.x - 9, y: second.y + 0.56 * Double(H) + 10, angle: 0.02, stretch: 0.3)
let scanC = try motif.scan(third, into: out.appendingPathComponent("c"), seed: 6)
let ratioHW = Double(H) / Double(W)
var three = pair
three.append(.init(name: "C", frames: scanC, lights: leds, light: LightField.estimate(scanC, lights: leds), previous: 1,
                   expected: PieceLink(scan: "b", moved: .up).shift(ratio: ratioHW)))
let three3 = try ScanJoin.place(maps + [try ScanJoin.map(of: three[2])], three, used: 0.8)
check(three3.matches.count >= 2 && error(three3.matches[1], second, third, motif) < 0.35, "a piece below: 90 % of points within \(f(error(three3.matches[1], second, third, motif))) mm, \(three3.matches.count) edges")
let back = PieceLink(scan: "a", moved: .right).shift(ratio: ratioHW)
check(ScanJoin.match(maps[1], maps[0], near: .init(x: back.x, y: back.y), used: 0.8) != nil, "the cloth moved to the right")

print(failures == 0 ? "all passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
