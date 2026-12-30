import Foundation
import CoreGraphics

/// Joins scans of a cloth that is larger than the dome into one RTI. The cloth is moved a little between scans, so
/// that neighbouring scans share a strip. Per pair of neighbours the strip is found and matched (`match`), then all
/// scans get their place together (`solve`), and the RTI coefficients are put into one picture (`join`).
///
/// Lengths are in widths of a photo, from its middle, x to the right and y down. A `Pose` says where a scan lies in
/// the joined picture: a point c of the picture is at rot(angle) · (c − (x, y)) in the scan.
enum ScanJoin {
    struct Pose: Equatable {
        var angle = 0.0
        var x = 0.0
        var y = 0.0

        func toScan(_ c: SIMD2<Double>) -> SIMD2<Double> { Self.turn(SIMD2(c.x - x, c.y - y), angle) }
        func toPicture(_ p: SIMD2<Double>) -> SIMD2<Double> { Self.turn(p, -angle) + SIMD2(x, y) }
        static func turn(_ p: SIMD2<Double>, _ a: Double) -> SIMD2<Double> {
            let c: Double = cos(a), s: Double = sin(a)
            let x: Double = c * p.x - s * p.y
            let y: Double = s * p.x + c * p.y
            return SIMD2<Double>(x, y)
        }
        /// where `o` lies in the photo of this scan
        func relative(_ o: Pose) -> Pose {
            let t = Self.turn(SIMD2(o.x - x, o.y - y), angle)
            return Pose(angle: o.angle - angle, x: t.x, y: t.y)
        }
        /// the pose of a scan that lies at `r` in the photo of this one
        func placing(_ r: Pose) -> Pose {
            let t = Self.turn(SIMD2(r.x, r.y), -angle)
            return Pose(angle: angle + r.angle, x: x + t.x, y: y + t.y)
        }
    }

    struct Scan {
        var name: String
        var frames: [URL]
        var lights: [[Double]]
        var light: LightField?
        var colour: ColorFit?
        /// the scan this one was laid against, and about where it lies in that one's photo
        var previous: Int?
        var expected = SIMD2<Double>(0, 0)
    }

    /// What matching needs of a scan: its average photo, small.
    struct Map {
        var width: Int
        var height: Int
        /// brightness without the slow changes, so that light and shade don't matter
        var detail: [Float]
        /// blurred red, green and blue, one value per cell of `cell` pixels
        var cols: Int
        var rows: Int
        var level: [[Float]]
        static let cell = 16
    }

    struct Match {
        var a: Int
        var b: Int
        var score: Double
        /// the same points of the cloth in both scans
        var pa: [SIMD2<Double>]
        var pb: [SIMD2<Double>]
        var pose: Pose
    }

    enum JoinError: LocalizedError {
        case noFit(String, String)
        case differentPhotos(String)
        case space
        var errorDescription: String? {
            switch self {
            case .noFit(let a, let b):
                return "“\(b)” doesn't fit on “\(a)”. They must share about a third of the picture, and the cloth must lie flat in both. Scan that piece again, or set the arrow to the way the cloth moved."
            case .differentPhotos(let n):
                return "“\(n)” was taken with another zoom or photo size. All pieces need the same zoom."
            case .space: return "There isn't enough free space on this iPhone to join these scans."
            }
        }
    }

    // MARK: - small pictures to match with

    static func map(of s: Scan, width: Int = 1024) throws -> Map {
        guard let first = s.frames.first, let size = ImageUtils.orientedSize(of: first) else { throw RelightError.io("Cannot read the photos of \(s.name)") }
        let w = min(width, size.width), h = max(1, Int((Double(size.height) * Double(w) / Double(size.width)).rounded()))
        let n = w * h, corrector = ColorCorrector(s.colour)
        var sum = [Float](repeating: 0, count: 3 * n), slope = sum
        let step = max(1, s.frames.count / 20)
        let used = Array(stride(from: 0, to: s.frames.count, by: step))
        // Per cell of the photo: how to work out the cloth's own brightness and slope from the photos. Each LED is in
        // a slightly different direction for each cell.
        let c = Map.cell, cols = w / c, rows = h / c, qc = (w + c - 1) / c, qr = (h + c - 1) / c
        let half = Double(max(w, h)) / 2, dome = s.light?.dome
        var Q = [Float](repeating: 0, count: 3 * used.count * qc * qr)
        for q in 0..<(qc * qr) {
            let px = Double(q % qc * c + c / 2), py = Double(q / qc * c + c / 2)
            let x: Double = (px - Double(w) / 2) / half
            let y: Double = (Double(h) / 2 - py) / half
            // the light correction already made up for how steeply the light falls here
            let l = used.map { i -> [Double] in
                guard let dome else { return s.lights[i] }
                let d = dome.direction(s.lights[i], x, y), k = s.lights[i][2] / max(0.05, d[2])
                return d.map { $0 * k }
            }
            guard let inv = LinAlg.pseudoInverse(l, ridge: 1e-4) else { throw RelightError.invalid("The light directions of \(s.name) are all alike.") }
            for u in used.indices { for a in 0..<3 { Q[(q * used.count + u) * 3 + a] = Float(inv[a][u]) } }
        }
        let lock = NSLock()
        var failed = false
        // a few at a time: each needs room for its photo
        DispatchQueue.concurrentPerform(iterations: min(4, used.count)) { part in
            let planes = UnsafeMutablePointer<Float>.allocate(capacity: 3 * n)
            defer { planes.deallocate() }
            for u in stride(from: part, to: used.count, by: 4) {
                autoreleasepool {
                    let i = used[u]
                    guard let img = ImageUtils.load(s.frames[i], maxPixel: max(w, h)) else { lock.lock(); failed = true; lock.unlock(); return }
                    let px = ImageUtils.rgba(img, width: w, height: h)
                    px.withUnsafeBufferPointer {
                        corrector.apply(rgba: $0.baseAddress!, width: w, height: h, planes: planes,
                                        gain: s.light?.gain[i], cols: s.light?.cols ?? 1, rows: s.light?.rows ?? 1, linear: true)
                    }
                    lock.lock()
                    sum.withUnsafeMutableBufferPointer { o in for j in 0..<(3 * n) { o[j] += planes[j] } }
                    slope.withUnsafeMutableBufferPointer { o in
                        Q.withUnsafeBufferPointer { Q in
                            for y in 0..<h {
                                for x in 0..<w {
                                    let j = y * w + x, q = ((y / c * qc + x / c) * used.count + u) * 3
                                    let r: Float = planes[j], g: Float = planes[n + j], b: Float = planes[2 * n + j]
                                    let v: Float = 0.299 * r + 0.587 * g + 0.114 * b
                                    o[j] += Q[q] * v
                                    o[n + j] += Q[q + 1] * v
                                    o[2 * n + j] += Q[q + 2] * v
                                }
                            }
                        }
                    }
                    lock.unlock()
                }
            }
        }
        if failed { throw RelightError.io("Cannot read the photos of \(s.name)") }
        let k = 1 / Float(used.count)
        var grey = [Float](repeating: 0, count: n)
        // How light or dark the cloth itself is. The plain average won't do: the light comes from the other side when the
        // same strip lies at the other edge of the photo, and the threads then seem to have moved.
        for i in 0..<n {
            let x: Float = slope[i], y: Float = slope[n + i], z: Float = slope[2 * n + i]
            let l: Float = (x * x + y * y + z * z).squareRoot()
            grey[i] = logf(max(1e-3, l))
        }
        let slow = blur(grey, w, h, radius: max(2, w / 48))
        let level = (0..<3).map { ch -> [Float] in
            (0..<(cols * rows)).map { q in
                var t: Float = 0
                for y in ((q / cols) * c)..<((q / cols + 1) * c) { for x in ((q % cols) * c)..<((q % cols + 1) * c) { t += sum[ch * n + y * w + x] } }
                return Float(ColorMath.encode(Double(t * k / Float(c * c))))
            }
        }
        return Map(width: w, height: h, detail: zip(grey, slow).map { $0 - $1 }, cols: cols, rows: rows, level: level)
    }

    /// Three box blurs in a row: close to a Gaussian.
    static func blur(_ v: [Float], _ w: Int, _ h: Int, radius r: Int) -> [Float] {
        var a = v, b = v
        for _ in 0..<3 {
            for y in 0..<h {
                var s: Float = 0, n: Float = 0
                for x in 0..<min(r, w) { s += a[y * w + x]; n += 1 }
                for x in 0..<w {
                    if x + r < w { s += a[y * w + x + r]; n += 1 }
                    if x - r - 1 >= 0 { s -= a[y * w + x - r - 1]; n -= 1 }
                    b[y * w + x] = s / n
                }
            }
            for x in 0..<w {
                var s: Float = 0, n: Float = 0
                for y in 0..<min(r, h) { s += b[y * w + x]; n += 1 }
                for y in 0..<h {
                    if y + r < h { s += b[(y + r) * w + x]; n += 1 }
                    if y - r - 1 >= 0 { s -= b[(y - r - 1) * w + x]; n -= 1 }
                    a[y * w + x] = s / n
                }
            }
        }
        return a
    }

    // MARK: - matching two scans

    /// Finds scan b in the photo of scan a. `near`: about where it should be. Of several places that fit equally
    /// well (a pattern that repeats) the one closest to `near` wins. `used`: the middle part of the photos that counts.
    static func match(_ a: Map, _ b: Map, index: (Int, Int) = (0, 1), near: Pose, used: Double,
                      reach: Double = 0.2, turn: Double = 6 * .pi / 180) -> Match? {
        guard a.width == b.width, a.height == b.height, let c = coarse(a, b, near: near, used: used, reach: reach, turn: turn), c.score > 0.2 else { return nil }
        let W = Double(a.width)
        var pose = c.pose, pa: [SIMD2<Double>] = [], pb: [SIMD2<Double>] = [], tried = 0
        for (half, rad, step) in [(24, 11, 2), (20, 4, 1)] {
            (pa, pb, tried) = patches(a, b, pose: pose, used: used, half: half, rad: rad, step: step)
            guard pa.count >= 8 else { return nil }
            var keep = Array(pa.indices)
            for _ in 0..<8 {
                pose = rigid(keep.map { pa[$0] }, keep.map { pb[$0] })
                let d = pa.indices.map { i -> Double in let e = pb[i] - pose.toScan(pa[i]); return (e.x * e.x + e.y * e.y).squareRoot() }
                let mid = keep.map { d[$0] }.sorted()[keep.count / 2]
                let next = pa.indices.filter { d[$0] < max(3 * mid, 1.5 / W) }
                if next.count < 8 || next == keep { break }
                keep = next
            }
            pa = keep.map { pa[$0] }; pb = keep.map { pb[$0] }
        }
        guard pa.count >= 10, Double(pa.count) > 0.3 * Double(tried) else { return nil }
        return Match(a: index.0, b: index.1, score: c.score, pa: pa, pb: pb, pose: pose)
    }

    /// Best turn and movement on small pictures (about 190 pixels wide), by comparing them at every place near the expected one.
    private static func coarse(_ a: Map, _ b: Map, near: Pose, used: Double, reach: Double, turn: Double) -> (pose: Pose, score: Double)? {
        let f = max(1, a.width / 192), w = a.width / f, h = a.height / f
        func small(_ m: Map) -> [Float] {
            var o = [Float](repeating: 0, count: w * h)
            for y in 0..<(h * f) { for x in 0..<(w * f) { o[(y / f) * w + x / f] += m.detail[y * m.width + x] } }
            return o.map { $0 / Float(f * f) }
        }
        let A = small(a), B = small(b)
        let W = Double(w), cx = W / 2, cy = Double(h) / 2
        let ux = Int(used * cx), uy = Int(used * cy)
        let R = max(2, Int(reach * W)), nx = Int((near.x * W).rounded()), ny = Int((near.y * W).rounded())
        let steps = max(1, Int((turn / (0.5 * .pi / 180)).rounded()))
        // the strip that both should share: less than half of it means that it isn't the right place
        let across: Int = max(0, 2 * ux - abs(nx)), along: Int = max(0, 2 * uy - abs(ny))
        let share = Double(across * along) / 4
        guard share > 100 else { return nil }
        var found = [(Double, Double, Pose)](repeating: (-1, -1, near), count: 2 * steps + 1)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2 * steps + 1) { q in
            let angle = near.angle + Double(q - steps) * 0.5 * .pi / 180, ca = Float(cos(angle)), sa = Float(sin(angle))
            // b turned back, on a larger canvas around its middle
            let S = Int((Double(ux * ux + uy * uy)).squareRoot()) + 2, sw = 2 * S + 1
            var T = [Float](repeating: .nan, count: sw * sw)
            for y in -S...S {
                for x in -S...S {
                    let fx = Float(x), fy = Float(y)
                    let px: Float = ca * fx - sa * fy, py: Float = sa * fx + ca * fy
                    if abs(px) > Float(ux) || abs(py) > Float(uy) { continue }
                    let gx: Float = px + Float(cx) - 0.5, gy: Float = py + Float(cy) - 0.5
                    let ix = max(0, min(w - 2, Int(gx))), iy = max(0, min(h - 2, Int(gy)))
                    T[(y + S) * sw + x + S] = between(B[iy * w + ix], B[iy * w + ix + 1], B[(iy + 1) * w + ix], B[(iy + 1) * w + ix + 1],
                                                      gx - Float(ix), gy - Float(iy))
                }
            }
            var best = (-1.0, -1.0, near)
            A.withUnsafeBufferPointer { A in T.withUnsafeBufferPointer { T in
                for dy in (ny - R)...(ny + R) {
                    for dx in (nx - R)...(nx + R) {
                        var n: Float = 0, s1: Float = 0, s2: Float = 0, s11: Float = 0, s22: Float = 0, s12: Float = 0
                        let y0 = max(-uy, dy - S), y1 = min(uy - 1, dy + S), x0 = max(-ux, dx - S), x1 = min(ux - 1, dx + S)
                        if y0 > y1 || x0 > x1 { continue }
                        var y = y0
                        while y <= y1 {
                            let ra = (y + h / 2) * w + w / 2, rb = (y - dy + S) * sw + S - dx
                            var x = x0 + (y - y0) % 4 / 2
                            while x <= x1 {
                                let v = T[rb + x]
                                if v == v {
                                    let u = A[ra + x]
                                    n += 1; s1 += u; s2 += v; s11 += u * u; s22 += v * v; s12 += u * v
                                }
                                x += 2
                            }
                            y += 2
                        }
                        if Double(n) < 0.45 * share { continue }
                        let va: Float = s11 - s1 * s1 / n, vb: Float = s22 - s2 * s2 / n
                        if va <= 1e-9 || vb <= 1e-9 { continue }
                        let common: Float = s12 - s1 * s2 / n
                        let score = Double(common / (va * vb).squareRoot())
                        let ox = dx - nx, oy = dy - ny
                        let off = Double(ox * ox + oy * oy) / Double(R * R)
                        let worth: Double = score - 0.06 * off
                        if worth > best.0 { best = (worth, score, Pose(angle: angle, x: (Double(dx) + 0.5) / W, y: (Double(dy) + 0.5) / W)) }
                    }
                }
            } }
            lock.lock(); found[q] = best; lock.unlock()
        }
        guard let top = found.max(by: { $0.0 < $1.0 }), top.1 > -1 else { return nil }
        return (top.2, top.1)
    }

    /// Value between four pixels: `a` `b` above, `c` `d` below.
    @inline(__always)
    private static func between(_ a: Float, _ b: Float, _ c: Float, _ d: Float, _ tx: Float, _ ty: Float) -> Float {
        let top: Float = a + (b - a) * tx
        let low: Float = c + (d - c) * tx
        return top + (low - top) * ty
    }

    /// Looks up small squares of a in b, near where `pose` puts them.
    private static func patches(_ a: Map, _ b: Map, pose: Pose, used: Double, half: Int, rad: Int, step: Int) -> ([SIMD2<Double>], [SIMD2<Double>], Int) {
        let w = a.width, h = a.height, W = Double(w), cx = W / 2, cy = Double(h) / 2
        let ux = used * cx - Double(half), uy = used * cy - Double(half)
        let gap = max(12, W / 38), margin = Double(half + rad) * 1.15 + 2
        var at: [SIMD2<Double>] = []
        for j in -40...40 {
            for i in -40...40 {
                let p = SIMD2(Double(i) * gap, Double(j) * gap)
                if p.x.magnitude > min(ux, cx - Double(half) - 2) || p.y.magnitude > min(uy, cy - Double(half) - 2) { continue }
                let q = pose.toScan(p / W) * W
                if q.x.magnitude > min(used * cx, cx - margin) || q.y.magnitude > min(used * cy, cy - margin) { continue }
                at.append(p)
            }
        }
        if at.count > 260 { let s = Double(at.count) / 260; at = (0..<260).map { at[Int(Double($0) * s)] } }
        var out = [(SIMD2<Double>, SIMD2<Double>)?](repeating: nil, count: at.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: at.count) { k in
            let r = lookUp(at[k], a, b, pose: pose, half: half, rad: rad, step: step)
            lock.lock(); out[k] = r; lock.unlock()
        }
        let ok = out.compactMap { $0 }
        return (ok.map { $0.0 }, ok.map { $0.1 }, at.count)
    }

    /// One square of a around `at` (pixels from the middle): the same point of the cloth in a and in b, or nil if it isn't clear.
    private static func lookUp(_ at: SIMD2<Double>, _ a: Map, _ b: Map, pose: Pose, half: Int, rad: Int, step: Int) -> (SIMD2<Double>, SIMD2<Double>)? {
        let w = a.width, h = a.height, W = Double(w), cx = W / 2, cy = Double(h) / 2
        let side = 2 * half / step + 1, reach = half + rad, span = 2 * reach + 1
        let ca = Float(cos(pose.angle)), sa = Float(sin(pose.angle))
        // the middle of pixel i is at i + 0.5 − width / 2
        let ax = Int((at.x + cx - 0.5).rounded()), ay = Int((at.y + cy - 0.5).rounded())
        let p = SIMD2<Double>(Double(ax) + 0.5 - cx, Double(ay) + 0.5 - cy)
        let q: SIMD2<Double> = pose.toScan(p / W) * W
        let qx = Float(q.x + cx - 0.5), qy = Float(q.y + cy - 0.5)

        // b around the expected place, turned like a
        var patch = [Float](repeating: 0, count: span * span)
        b.detail.withUnsafeBufferPointer { B in
            for y in -reach...reach {
                for x in -reach...reach {
                    let fx = Float(x), fy = Float(y)
                    let gx: Float = qx + ca * fx - sa * fy
                    let gy: Float = qy + sa * fx + ca * fy
                    let ix = max(0, min(w - 2, Int(gx))), iy = max(0, min(h - 2, Int(gy)))
                    let i = iy * w + ix
                    patch[(y + reach) * span + x + reach] = between(B[i], B[i + 1], B[i + w], B[i + w + 1], gx - Float(ix), gy - Float(iy))
                }
            }
        }
        var ref = [Float](repeating: 0, count: side * side)
        var mean: Float = 0
        for y in 0..<side {
            let row = (ay - half + y * step) * w + ax - half
            for x in 0..<side { ref[y * side + x] = a.detail[row + x * step]; mean += ref[y * side + x] }
        }
        mean /= Float(side * side)
        var va: Float = 0
        for i in ref.indices { ref[i] -= mean; va += ref[i] * ref[i] }
        if va < 1e-6 { return nil }

        let R = 2 * rad + 1, count = Float(side * side)
        var score = [Float](repeating: -1, count: R * R), best = 0
        patch.withUnsafeBufferPointer { P in
            ref.withUnsafeBufferPointer { F in
                for oy in 0..<R {
                    for ox in 0..<R {
                        var s: Float = 0, ss: Float = 0, c: Float = 0
                        for y in 0..<side {
                            let row = (oy + y * step) * span + ox, r = y * side
                            for x in 0..<side { let v = P[row + x * step]; s += v; ss += v * v; c += v * F[r + x] }
                        }
                        let vb: Float = ss - s * s / count
                        let v: Float = vb > 1e-6 ? c / (va * vb).squareRoot() : -1
                        score[oy * R + ox] = v
                        if v > score[best] { best = oy * R + ox }
                    }
                }
            }
        }
        let bx = best % R, by = best / R
        guard score[best] > 0.4, bx > 0, by > 0, bx < R - 1, by < R - 1 else { return nil }
        func peak(_ l: Float, _ c: Float, _ r: Float) -> Double {
            let d = l - 2 * c + r
            return d < -1e-9 ? Double(0.5 * (l - r) / d) : 0
        }
        let sx = Double(bx - rad) + peak(score[best - 1], score[best], score[best + 1])
        let sy = Double(by - rad) + peak(score[best - R], score[best], score[best + R])
        let found: SIMD2<Double> = q + Pose.turn(SIMD2<Double>(sx, sy), pose.angle)
        return (p / W, found / W)
    }

    /// The turn and movement that bring points `a` onto points `b` best.
    static func rigid(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> Pose {
        let n = Double(a.count), ma = a.reduce(SIMD2(0, 0), +) / n, mb = b.reduce(SIMD2(0, 0), +) / n
        var s = 0.0, c = 0.0
        for (p, q) in zip(a, b) {
            let u = p - ma, v = q - mb
            let dot: Double = u.x * v.x + u.y * v.y, cross: Double = u.x * v.y - u.y * v.x
            c += dot
            s += cross
        }
        let angle = atan2(s, c), t = ma - Pose.turn(mb, -angle)
        return Pose(angle: angle, x: t.x, y: t.y)
    }

    // MARK: - a place for every scan

    /// Places all scans together, so that small errors don't add up along the row. The first scan stays where it is.
    static func solve(_ start: [Pose], _ matches: [Match]) -> [Pose] {
        var pose = start
        let n = 3 * (start.count - 1)
        guard n > 0 else { return pose }
        for _ in 0..<8 {
            var a = [[Double]](repeating: [Double](repeating: 0, count: n), count: n), g = [Double](repeating: 0, count: n)
            for m in matches {
                let A = pose[m.a], B = pose[m.b]
                for (p, q) in zip(m.pa, m.pb) {
                    let e = A.toPicture(p) - B.toPicture(q)
                    // how the two places move with each unknown
                    let da = turnBy(p, A.angle), db = turnBy(q, B.angle)
                    var row: [(Int, SIMD2<Double>)] = []
                    if m.a > 0 { let i = 3 * (m.a - 1); row += [(i, da), (i + 1, SIMD2(1, 0)), (i + 2, SIMD2(0, 1))] }
                    if m.b > 0 { let i = 3 * (m.b - 1); row += [(i, SIMD2(0, 0) - db), (i + 1, SIMD2(-1, 0)), (i + 2, SIMD2(0, -1))] }
                    for (i, u) in row {
                        let ue: Double = u.x * e.x + u.y * e.y
                        g[i] -= ue
                        for (j, v) in row {
                            let uv: Double = u.x * v.x + u.y * v.y
                            a[i][j] += uv
                        }
                    }
                }
            }
            for i in 0..<n { a[i][i] += 1e-9 }
            guard let inv = LinAlg.invert(a) else { break }
            for i in 0..<n {
                var d = 0.0
                for j in 0..<n { d += inv[i][j] * g[j] }
                switch i % 3 {
                case 0: pose[i / 3 + 1].angle += d
                case 1: pose[i / 3 + 1].x += d
                default: pose[i / 3 + 1].y += d
                }
            }
        }
        return pose
    }

    /// change of rot(−angle) · p with the angle
    private static func turnBy(_ p: SIMD2<Double>, _ a: Double) -> SIMD2<Double> {
        let c: Double = cos(a), s: Double = sin(a)
        let x: Double = c * p.y - s * p.x
        let y: Double = 0 - c * p.x - s * p.y
        return SIMD2<Double>(x, y)
    }

    /// Matches every scan with the one it was laid against, and with any other scan that it turns out to touch.
    static func place(_ maps: [Map], _ scans: [Scan], used: Double) throws -> (poses: [Pose], matches: [Match]) {
        var poses = [Pose](repeating: Pose(), count: scans.count), matches: [Match] = []
        for i in scans.indices.dropFirst() {
            let j = scans[i].previous ?? i - 1
            guard maps[i].width == maps[0].width, maps[i].height == maps[0].height else { throw JoinError.differentPhotos(scans[i].name) }
            guard let m = match(maps[j], maps[i], index: (j, i), near: Pose(x: scans[i].expected.x, y: scans[i].expected.y), used: used) else {
                throw JoinError.noFit(scans[j].name, scans[i].name)
            }
            matches.append(m)
            poses[i] = poses[j].placing(m.pose)
        }
        poses = solve(poses, matches)
        let ratio = Double(maps[0].height) / Double(maps[0].width)
        for i in scans.indices {
            for j in scans.indices where j > i && !matches.contains(where: { $0.a == i && $0.b == j || $0.a == j && $0.b == i }) {
                let near = poses[i].relative(poses[j])
                let sx: Double = max(0, used - abs(near.x)), sy: Double = max(0, used * ratio - abs(near.y))
                let share: Double = sx * sy / (used * used * ratio)
                if share > 0.08, let m = match(maps[i], maps[j], index: (i, j), near: near, used: used, reach: 0.05, turn: 1.5 * .pi / 180) { matches.append(m) }
            }
        }
        return (solve(poses, matches), matches)
    }

    /// Cloth stretches a little when it is moved. After placing the scans the threads can still be a fraction of a
    /// millimetre apart; each scan is bent halfway towards its neighbour, only near the shared strip.
    struct Bend {
        static let cols = 33, rows = 33
        /// size of the photo in widths
        var height: Double
        var d = [SIMD2<Double>](repeating: SIMD2(0, 0), count: cols * rows)

        init(height: Double, at: [SIMD2<Double>], move: [SIMD2<Double>]) {
            self.height = height
            guard !at.isEmpty else { return }
            let s = 2 * 0.05 * 0.05
            for y in 0..<Self.rows {
                for x in 0..<Self.cols {
                    let px: Double = Double(x) / Double(Self.cols - 1) - 0.5
                    let py: Double = Double(y) / Double(Self.rows - 1) - 0.5
                    let p = SIMD2<Double>(px, py * height)
                    var t = SIMD2<Double>(0, 0), w = 0.6
                    for (q, m) in zip(at, move) {
                        let e: SIMD2<Double> = p - q
                        let far: Double = e.x * e.x + e.y * e.y
                        let k: Double = exp(-far / s)
                        t += m * k
                        w += k
                    }
                    d[y * Self.cols + x] = t / w
                }
            }
        }

        func callAsFunction(_ p: SIMD2<Double>) -> SIMD2<Double> {
            let mx = Double(Self.cols - 1), my = Double(Self.rows - 1)
            let fx: Double = max(0, min(mx, (p.x + 0.5) * mx))
            let fy: Double = max(0, min(my, (p.y / height + 0.5) * my))
            let i = min(Int(fx), Self.cols - 2), j = min(Int(fy), Self.rows - 2), tx = fx - Double(i), ty = fy - Double(j)
            let k = j * Self.cols + i
            let a: SIMD2<Double> = d[k], b: SIMD2<Double> = d[k + 1]
            let c: SIMD2<Double> = d[k + Self.cols], e: SIMD2<Double> = d[k + Self.cols + 1]
            let top: SIMD2<Double> = a + (b - a) * tx
            let low: SIMD2<Double> = c + (e - c) * tx
            return top + (low - top) * ty
        }
    }

    static func bends(_ poses: [Pose], _ matches: [Match], height: Double) -> [Bend] {
        poses.indices.map { i in
            var at: [SIMD2<Double>] = [], move: [SIMD2<Double>] = []
            for m in matches where m.a == i || m.b == i {
                for (p, q) in zip(m.pa, m.pb) {
                    let ca = poses[m.a].toPicture(p), cb = poses[m.b].toPicture(q)
                    at.append(m.a == i ? p : q)
                    move.append((m.a == i ? cb - ca : ca - cb) / 2)
                }
            }
            return Bend(height: height, at: at, move: move)
        }
    }

    /// Factors per scan and colour that make the shared strips equally bright.
    static func levels(_ maps: [Map], _ matches: [Match]) -> [[Float]] {
        let n = maps.count
        func value(_ m: Map, _ p: SIMD2<Double>, _ c: Int) -> Double {
            let w = Double(m.width)
            let x = Int((p.x + 0.5) * w) / Map.cell
            let y = Int(p.y * w + Double(m.height) / 2) / Map.cell
            return Double(m.level[c][max(0, min(m.rows - 1, y)) * m.cols + max(0, min(m.cols - 1, x))])
        }
        var out = [[Float]](repeating: [1, 1, 1], count: n)
        guard n > 1 else { return out }
        for c in 0..<3 {
            // logarithms; their average stays 0
            var a = [[Double]](repeating: [Double](repeating: 1e-3, count: n), count: n), g = [Double](repeating: 0, count: n)
            for m in matches {
                let r = zip(m.pa, m.pb).map { p, q -> Double in
                    let u = max(1e-3, value(maps[m.a], p, c)), v = max(1e-3, value(maps[m.b], q, c))
                    return log(u / v)
                }.sorted()
                let d = r[r.count / 2]
                a[m.a][m.a] += 1; a[m.b][m.b] += 1; a[m.a][m.b] -= 1; a[m.b][m.a] -= 1
                g[m.a] -= d; g[m.b] += d
            }
            guard let inv = LinAlg.invert(a) else { continue }
            for i in 0..<n {
                var v = 0.0
                for j in 0..<n { v += inv[i][j] * g[j] }
                out[i][c] = Float(min(2, max(0.5, exp(v))))
            }
        }
        return out
    }

    // MARK: - one picture

    struct Layout {
        /// pixels per photo width
        var scale: Double
        var width: Int
        var height: Int
        /// top left corner, in photo widths
        var x: Double
        var y: Double
    }

    private static func cornersOf(_ p: Pose, _ hx: Double, _ hy: Double) -> [SIMD2<Double>] {
        let c: [SIMD2<Double>] = [SIMD2(-hx, -hy), SIMD2(hx, -hy), SIMD2(-hx, hy), SIMD2(hx, hy)]
        return c.map { p.toPicture($0) }
    }

    private static func bounds(_ c: [SIMD2<Double>]) -> (Double, Double, Double, Double) {
        let x: [Double] = c.map { $0.x }, y: [Double] = c.map { $0.y }
        return (x.min()!, x.max()!, y.min()!, y.max()!)
    }

    /// The picture that holds all scans: cut to the largest rectangle without empty corners, unless that would throw
    /// away too much (scans in an L, for example).
    static func layout(_ poses: [Pose], ratio: Double, used: Double, pieceWidth: Int, maxPixels: Int, maxSide: Int) -> Layout {
        let hx = used / 2, hy = used * ratio / 2
        let corners: [SIMD2<Double>] = poses.flatMap { cornersOf($0, hx, hy) }
        var (x0, x1, y0, y1) = bounds(corners)
        let n = 160.0, step = max(x1 - x0, y1 - y0) / n
        let c = max(1, Int((x1 - x0) / step)), r = max(1, Int((y1 - y0) / step))
        var filled = 0, best = (area: 0, x: 0, y: 0, w: c, h: r), up = [Int](repeating: 0, count: c)
        for y in 0..<r {
            for x in 0..<c {
                let px: Double = x0 + (Double(x) + 0.5) * step
                let py: Double = y0 + (Double(y) + 0.5) * step
                let p = SIMD2<Double>(px, py)
                let on = poses.contains { let q = $0.toScan(p); return q.x.magnitude < hx - 0.6 * step && q.y.magnitude < hy - 0.6 * step }
                up[x] = on ? up[x] + 1 : 0
                if on { filled += 1 }
            }
            for x in 0..<c {
                var low = Int.max
                for x2 in x..<c {
                    low = min(low, up[x2])
                    if low == 0 { break }
                    let area = low * (x2 - x + 1)
                    if area > best.area { best = (area, x, y - low + 1, x2 - x + 1, low) }
                }
            }
        }
        if Double(best.area) > 0.7 * Double(filled) {
            (x0, y0) = (x0 + Double(best.x) * step, y0 + Double(best.y) * step)
            (x1, y1) = (x0 + Double(best.w) * step, y0 + Double(best.h) * step)
        }
        let W = x1 - x0, H = y1 - y0
        let bySide: Double = Double(maxSide) / max(W, H)
        let byArea: Double = (Double(maxPixels) / (W * H)).squareRoot()
        let scale: Double = min(Double(pieceWidth), min(bySide, byArea))
        return Layout(scale: scale, width: max(1, Int(W * scale)), height: max(1, Int(H * scale)), x: x0, y: y0)
    }

    struct Result {
        var width: Int
        var height: Int
        /// pixels per photo width: gives the real size
        var scale: Double
        var lightsUsed: Int
        var seconds: Double
        /// how far apart the same threads were after placing the scans, in photo widths
        var error: Double
    }

    /// Joins the scans into one RTI in `output`. `used`: the middle part of each photo that is used.
    static func join(_ scans: [Scan], basis: RTIBasis, used: Double, pieceSide: Int, maxPixels: Int = 7_000_000, maxSide: Int = 4096,
                     pixelSizeMM: ((Double) -> Double?)? = nil, output: URL, progress: (Double, String) -> Void) throws -> Result {
        let t0 = Date(), n = scans.count
        guard let f = scans.first?.frames.first, let size = ImageUtils.orientedSize(of: f) else { throw RelightError.io("Cannot read the photos") }
        var maps: [Map] = []
        for (i, s) in scans.enumerated() {
            progress(0.2 * Double(i) / Double(n), "Looking at scan \(i + 1) of \(n)")
            maps.append(try map(of: s))
        }
        progress(0.2, "Finding the edges")
        let (poses, matches) = try place(maps, scans, used: used)
        let ratio = Double(size.height) / Double(size.width)
        let bend = bends(poses, matches, height: ratio), level = levels(maps, matches)
        let gaps = matches.flatMap { m in zip(m.pa, m.pb).map { p, q -> Double in
            let e = poses[m.a].toPicture(p) - poses[m.b].toPicture(q); return (e.x * e.x + e.y * e.y).squareRoot()
        } }.sorted()

        let (pw, _) = ImageUtils.fit(width: size.width, height: size.height, maxSide: pieceSide)
        let L = layout(poses, ratio: ratio, used: used, pieceWidth: pw, maxPixels: maxPixels, maxSide: maxSide)
        let w = Int(L.scale.rounded()), h = max(1, Int((Double(size.height) * Double(w) / Double(size.width)).rounded()))
        let CW = L.width, CH = L.height, k = basis.nCoeffs, npx = w * h

        // each scan's coefficients go to a file, so that only one scan is in memory at a time
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("join-\(UUID().uuidString)", isDirectory: true)
        let need = Int64(n) * Int64(npx) * Int64(3 * k + 3) * 4 + 100_000_000
        if let free = try? FileManager.default.attributesOfFileSystem(forPath: NSTemporaryDirectory())[.systemFreeSize] as? NSNumber, free.int64Value < need { throw JoinError.space }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var files: [Data] = []
        for (i, s) in scans.enumerated() {
            let part = 0.6 / Double(n), from = 0.25 + part * Double(i)
            try autoreleasepool {
                let fit = try RTIBuilder.fit(frames: s.frames, lights: turned(s.lights, poses[i].angle), basis: basis, width: w, height: h,
                                             colour: s.colour, light: s.light) { p, _ in progress(from + part * p, "Fitting scan \(i + 1) of \(n)") }
                let url = tmp.appendingPathComponent("\(i)")
                guard FileManager.default.createFile(atPath: url.path, contents: nil), let out = FileHandle(forWritingAtPath: url.path), let nrm = fit.normals else { throw JoinError.space }
                defer { try? out.close() }
                for j in 0..<k {
                    try out.write(contentsOf: Data(bytesNoCopy: fit.coef + 3 * j * npx, count: 3 * npx * 4, deallocator: .none))
                }
                try out.write(contentsOf: Data(bytesNoCopy: nrm, count: 3 * npx * 4, deallocator: .none))
            }
            files.append(try Data(contentsOf: tmp.appendingPathComponent("\(i)"), options: .alwaysMapped))
        }

        progress(0.86, "Joining")
        let places = scans.indices.map { Place(pose: poses[$0], bend: bend[$0], layout: L, used: used, ratio: ratio, w: w, h: h) }
        // Where scans overlap, the one whose edge is furthest away wins, with a soft border between them. Without
        // light correction the border must be wide, or it would show.
        let even = scans.allSatisfy { $0.light != nil }
        let soft = Float((even ? 0.025 : 0.12) * Double(w))
        let far = UnsafeMutablePointer<Float>.allocate(capacity: CW * CH), total = UnsafeMutablePointer<Float>.allocate(capacity: CW * CH)
        far.initialize(repeating: 0, count: CW * CH); total.initialize(repeating: 0, count: CW * CH)
        defer { far.deallocate(); total.deallocate() }
        for p in places { p.each { c, i in far[c] = max(far[c], p.edge[i]) } }
        for p in places { p.each { c, i in total[c] += p.weight(i, far[c], soft) } }
        let canvas = UnsafeMutablePointer<Float>.allocate(capacity: 3 * CW * CH)
        defer { canvas.deallocate() }
        func compose(_ plane: Int, _ gains: [[Float]]) -> UnsafePointer<Float> {
            canvas.initialize(repeating: 0, count: 3 * CW * CH)
            for (s, p) in places.enumerated() {
                files[s].withUnsafeBytes { raw in
                    let src = raw.bindMemory(to: Float.self).baseAddress! + 3 * plane * npx
                    p.each { c, i in
                        let a = p.weight(i, far[c], soft)
                        if a <= 0 { return }
                        let t = a / total[c]
                        sample(src, w, h, p.sx[i], p.sy[i]) { ch, v in canvas[ch * CW * CH + c] += t * gains[s][ch] * v }
                    }
                }
            }
            return UnsafePointer(canvas)
        }
        try RTIBuilder.write(width: CW, height: CH, basis: basis, lights: scans[0].lights, pixelSizeMM: pixelSizeMM.flatMap { $0(L.scale) }, output: output,
                             plane: { compose($0, level) }, normals: { compose(k, [[Float]](repeating: [1, 1, 1], count: n)) }) { progress(0.86 + 0.14 * $0, $1) }
        return Result(width: CW, height: CH, scale: L.scale, lightsUsed: scans.map(\.lights.count).min() ?? 0,
                      seconds: Date().timeIntervalSince(t0), error: gaps.isEmpty ? 0 : gaps[gaps.count / 2])
    }

    /// Light directions (x right, y up) as seen in the joined picture, for a scan that was turned.
    static func turned(_ lights: [[Double]], _ a: Double) -> [[Double]] {
        let c: Double = cos(a), s: Double = sin(a)
        return lights.map { l -> [Double] in
            let x: Double = c * l[0] - s * l[1]
            let y: Double = s * l[0] + c * l[1]
            return [x, y, l[2]]
        }
    }

    /// For the part of the picture that a scan covers: where each pixel is in the scan, and how far from its edge.
    private final class Place {
        let x0: Int, y0: Int, cols: Int, rows: Int, canvas: Int
        let sx: UnsafeMutablePointer<Float>, sy: UnsafeMutablePointer<Float>, edge: UnsafeMutablePointer<Float>

        init(pose: Pose, bend: Bend, layout L: Layout, used: Double, ratio: Double, w: Int, h: Int) {
            let hx = used / 2, hy = used * ratio / 2, W = Double(w)
            let (x0, x1, y0, y1) = ScanJoin.bounds(ScanJoin.cornersOf(pose, hx, hy))
            let a = max(0, Int((x0 - L.x) * L.scale) - 2), b = min(L.width, Int((x1 - L.x) * L.scale) + 3)
            let d = max(0, Int((y0 - L.y) * L.scale) - 2), e = min(L.height, Int((y1 - L.y) * L.scale) + 3)
            let cols = max(0, b - a), rows = max(0, e - d)
            self.x0 = a; self.y0 = d; canvas = L.width
            self.cols = cols; self.rows = rows
            let n = max(1, cols * rows)
            let sx = UnsafeMutablePointer<Float>.allocate(capacity: n), sy = UnsafeMutablePointer<Float>.allocate(capacity: n), edge = UnsafeMutablePointer<Float>.allocate(capacity: n)
            self.sx = sx; self.sy = sy; self.edge = edge
            DispatchQueue.concurrentPerform(iterations: rows) { j in
                let ay: Double = L.y + (Double(d + j) + 0.5) / L.scale
                for i in 0..<cols {
                    let ax: Double = L.x + (Double(a + i) + 0.5) / L.scale
                    let p0: SIMD2<Double> = pose.toScan(SIMD2<Double>(ax, ay))
                    let p: SIMD2<Double> = p0 - Pose.turn(bend(p0), pose.angle)
                    let k = j * cols + i
                    let inside: Double = min(hx - abs(p.x), hy - abs(p.y))
                    sx[k] = Float(p.x * W + W / 2 - 0.5)
                    sy[k] = Float(p.y * W + Double(h) / 2 - 0.5)
                    edge[k] = Float(max(0, inside) * W)
                }
            }
        }

        deinit { sx.deallocate(); sy.deallocate(); edge.deallocate() }

        /// `body(pixel in the picture, index in sx, sy and edge)`, rows in parallel
        func each(_ body: (Int, Int) -> Void) {
            DispatchQueue.concurrentPerform(iterations: rows) { j in
                for i in 0..<cols where edge[j * cols + i] > 0 { body((y0 + j) * canvas + x0 + i, j * cols + i) }
            }
        }

        func weight(_ i: Int, _ far: Float, _ soft: Float) -> Float { max(0, edge[i] - max(0, far - soft)) }
    }

    /// Cubic interpolation, which keeps the threads sharp. `src` holds three planes.
    @inline(__always)
    private static func sample(_ src: UnsafePointer<Float>, _ w: Int, _ h: Int, _ x: Float, _ y: Float, _ put: (Int, Float) -> Void) {
        let ix = Int(x.rounded(.down)), iy = Int(y.rounded(.down))
        let u = cubic(x - Float(ix)), v = cubic(y - Float(iy))
        let xs = SIMD4<Int>(max(0, min(w - 1, ix - 1)), max(0, min(w - 1, ix)), max(0, min(w - 1, ix + 1)), max(0, min(w - 1, ix + 2)))
        for c in 0..<3 {
            let p = src + c * w * h
            var s: Float = 0
            for j in 0..<4 {
                let row = p + max(0, min(h - 1, iy - 1 + j)) * w
                let left: Float = u[0] * row[xs[0]] + u[1] * row[xs[1]]
                let right: Float = u[2] * row[xs[2]] + u[3] * row[xs[3]]
                s += v[j] * (left + right)
            }
            put(c, s)
        }
    }

    @inline(__always)
    private static func cubic(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        let a: Float = t2 - 0.5 * (t + t3)
        let b: Float = 1 - 2.5 * t2 + 1.5 * t3
        let c: Float = 0.5 * t + 2 * t2 - 1.5 * t3
        let d: Float = 0.5 * (t3 - t2)
        return SIMD4<Float>(a, b, c, d)
    }
}
