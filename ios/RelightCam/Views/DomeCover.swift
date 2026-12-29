import SwiftUI

/// The cloth on the start screen: a small damask, drawn from its threads. Ground and figure have the same colour
/// and differ only in which threads lie on top, so the figure comes and goes with the light. That is also what an
/// RTI of such a textile shows.
final class Damask: Sendable {
    static let side = 480
    private static let thread = 3, tones = 8
    /// for every pixel: which of the few kinds of thread surface it is, and how bright that thread is
    private let kinds: [UInt16]

    /// 1 inside the figure: a pointed lozenge with a flower in it, repeated in half-drop
    private static func isFigure(_ u: Double, _ v: Double) -> Bool {
        func at(_ x: Double, _ y: Double) -> Bool {
            let r = hypot(x, y * 0.8), t = atan2(y * 0.8, x)
            let lozenge = abs(x) / 0.4 + abs(y) / 0.5
            if lozenge > 0.82 && lozenge < 1 { return true }
            let petal = 0.2 * (0.62 + 0.38 * abs(cos(3 * t)))
            return r < petal && r > 0.045
        }
        let x = u - floor(u) - 0.5, y = v - floor(v) - 0.5
        return at(x, y) || at(x - (x < 0 ? -0.5 : 0.5), y - (y < 0 ? -0.5 : 0.5))
    }

    init() {
        let side = Self.side, t = Self.thread, n = side / t
        var seed = 7
        var tone: [Int] = []
        for _ in 0..<(2 * n) {
            seed = (seed * 16807) % 2147483647
            tone.append(min(Self.tones - 1, seed * Self.tones / 2147483647))
        }
        var warpOnTop = [Bool](repeating: false, count: n * n)
        for j in 0..<n {
            for i in 0..<n {
                let step = (i * 2 + j) % 5 // five-end satin
                warpOnTop[j * n + i] = Self.isFigure(Double(i) / Double(n) * 2, Double(j) / Double(n) * 1.6) ? step == 0 : step != 0
            }
        }
        var out = [UInt16](repeating: 0, count: side * side)
        for y in 0..<side {
            let j = y / t, b = y % t
            for x in 0..<side {
                let i = x / t, a = x % t
                let warp = warpOnTop[j * n + i], step = (i * 2 + j) % 5
                let across = warp ? a : b, along = step * t + (warp ? b : a)
                let surface = (warp ? 0 : 1) * t * 5 * t + across * 5 * t + along
                out[y * side + x] = UInt16(surface * Self.tones + tone[warp ? i : n + j])
            }
        }
        kinds = out
    }

    /// The cloth under light from direction (x right, y up, z to the viewer).
    func image(light l: SIMD3<Double>) -> CGImage? {
        let t = Self.thread, tones = Self.tones
        let sum = l + SIMD3<Double>(0, 0, 1), length = (sum * sum).sum().squareRoot(), h = sum / length
        let low = 1 - l.z, gain = 1.15 + 0.75 * low * low // low lights are set brighter, as in a real scan
        var colours: [UInt32] = []
        colours.reserveCapacity(2 * t * 5 * t * tones)
        for kind in 0..<2 {
            let warp = kind == 0
            for a in 0..<t {
                let across = (Double(a) + 0.5) / Double(t) * 2 - 1, slope = across * 0.75 // the thread is round
                let edge = 1 - 0.3 * across * across * across * across
                for f in 0..<(5 * t) {
                    let arch = -(Double(f) / Double(t) - 2.5) * 0.035 // a float lies in a slight arch
                    let nx = warp ? slope : arch, ny = warp ? arch : -slope
                    let q = 1 / (1 + nx * nx + ny * ny).squareRoot()
                    let diffuse = max(0, (nx * l.x + ny * l.y + l.z) * q)
                    let run = (warp ? h.y : h.x) - arch * h.z
                    let side = max(0, (nx * h.x + ny * h.y + h.z) * q)
                    let sharp = exp(-26 * run * run), wide = side * side // silk: sharp along the thread, wide around it
                    let gloss = sharp * wide * (0.45 + 0.75 * l.z)
                    let red = 8 + 30 * diffuse + 62 * gloss
                    let green = 20 + 78 * diffuse + 92 * gloss
                    let blue = 44 + 156 * diffuse + 130 * gloss
                    for k in 0..<tones {
                        let tone = 0.94 + 0.12 * (Double(k) + 0.5) / Double(tones)
                        let c = tone * edge * gain
                        let r = UInt32(min(255, c * red)), g = UInt32(min(255, c * green)), b = UInt32(min(255, c * blue))
                        var colour: UInt32 = 0xFF00_0000
                        colour |= r
                        colour |= g << 8
                        colour |= b << 16
                        colours.append(colour)
                    }
                }
            }
        }
        var pixels = [UInt32](repeating: 0, count: kinds.count)
        kinds.withUnsafeBufferPointer { from in
            colours.withUnsafeBufferPointer { table in
                pixels.withUnsafeMutableBufferPointer { to in
                    for i in 0..<from.count { to[i] = table[Int(from[i])] }
                }
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: Self.side, height: Self.side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.side * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The dome from above with a cloth under it. Its lights go round once; then the light follows your finger.
struct DomeCover: View {
    /// as in the booklet: LED 1 at the top
    private static let lights: [SIMD3<Double>] = DomePlan.lights.map { SIMD3<Double>(-$0[0], -$0[1], $0[2]) }
    private static let directions: [[Double]?] = lights.map { [$0.x, $0.y, $0.z] }
    /// the LED where the figure of the cloth shows well
    private static let rest: Int = {
        let good = SIMD3<Double>(-0.25, 0.68, 0.69)
        func off(_ i: Int) -> Double {
            let d = lights[i] - good
            return (d * d).sum()
        }
        return lights.indices.min { off($0) < off($1) } ?? 0
    }()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var damask: Damask?
    @State private var cloth: CGImage?
    @State private var lit = 0
    @State private var touched = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height), plan = LightPlan.Layout(Self.directions, in: geo.size)
            ZStack {
                if let cloth {
                    Image(decorative: cloth, scale: 1).resizable().interpolation(.high).frame(width: side * 0.56, height: side * 0.56)
                }
                LightPlan(directions: Self.directions)
                Canvas { ctx, _ in
                    if let p = plan.lights[lit] { LightPlan.drawLit(ctx, at: p, number: lit + 1, side: side) }
                }
                .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                touched = true
                if let i = plan.nearest(to: v.location) { show(i) }
            })
        }
        .aspectRatio(1, contentMode: .fit)
        .task {
            if damask == nil { damask = await Task.detached(priority: .userInitiated) { Damask() }.value }
            if !reduceMotion {
                for i in Self.lights.indices {
                    guard !touched, !Task.isCancelled else { return }
                    show(i)
                    try? await Task.sleep(for: .milliseconds(45))
                }
            }
            if !touched { show(Self.rest) }
        }
        .accessibilityElement()
        .accessibilityLabel("The light dome seen from above, with a textile under it")
    }

    private func show(_ i: Int) {
        guard i != lit || cloth == nil else { return }
        lit = i
        cloth = damask?.image(light: Self.lights[i])
    }
}

/// The start screen while there are no scans yet, like the cover of the booklet.
struct CoverView: View {
    let newCapture: () -> Void
    let demo: () -> Void
    let help: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Overline("Textile scanner")
                Text("relightCam").font(.inter(size: 52, .thin)).tracking(-0.8).foregroundStyle(Look.ink)
                    .accessibilityAddTraits(.isHeader)
                DomeCover().frame(maxWidth: 380).frame(maxWidth: .infinity).padding(.vertical, 14)
                Text("Move the light over your textile").font(.inter(.headline, .semibold)).foregroundStyle(Look.ink)
                Text("Take one photo per light. relightCam turns them into an image you can relight, measure and drape in 3D.")
                    .font(.inter(.subheadline)).foregroundStyle(Look.dim).padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(action: newCapture) { Label("New capture", systemImage: "camera") }.buttonStyle(.boxMain)
                    Button("Try the demo", action: demo).buttonStyle(.box)
                }
                .padding(.top, 18)
                Button(action: help) { Text("How it works").underline() }
                    .font(.inter(.subheadline)).foregroundStyle(Look.dim).buttonStyle(.plain)
                    .frame(minHeight: 44).padding(.top, 6)
            }
            .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Look.page)
        .titleOnPage("relightCam")
    }
}
