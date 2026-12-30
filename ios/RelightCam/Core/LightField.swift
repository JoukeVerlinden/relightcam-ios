import Foundation
import CoreGraphics

/// Evens out the light of a scan. An LED in a small dome lights the near side of the cloth more than the far
/// side, so a photo is bright on one side and dark on the other, and the RTI shows that as a slope in the cloth
/// and as uneven colour. This holds, for every photo, what each part of it must be multiplied by to look as if
/// its light came from far away: a flat matt surface then has the same brightness everywhere.
///
/// There are two ways to know that:
/// - `white`: a scan of a plain white sheet, which shows directly how each LED lights the picture;
/// - `estimate`: from the photos of the cloth itself. What the cloth looks like is the same in every photo, so
///   the differences between photos come from the light. A model of the dome (LEDs on a sphere, aimed at its
///   middle, light that falls off with the square of the distance) with four unknowns is fitted to them.
struct LightField {
    enum Source: Equatable {
        case white
        case photos
        /// the light was already even
        case even
    }

    let cols: Int
    let rows: Int
    /// one grid per photo, in rows from the top: factors for linear light
    let gain: [[Float]]
    let source: Source
    /// how uneven the light was: the typical difference within a photo (0.5 = about 50 %)
    let unevenness: Double
    /// the dome that explains the light, when there is one: gives each LED's direction at any place in the photo
    var dome: Dome?

    static let cells = 48
    private static let limits: ClosedRange<Float> = 0.1...8

    /// Average linear brightness of a photo in cols × rows cells.
    static func brightness(of url: URL, cols: Int, rows: Int) -> [Float]? {
        let f = 6, w = cols * f, h = rows * f
        guard let img = ImageUtils.load(url, maxPixel: max(w, h)) else { return nil }
        let px = ImageUtils.rgba(img, width: w, height: h)
        let table = PalletReader.decodeTable.map(Float.init)
        var out = [Float](repeating: 0, count: cols * rows)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let r: Float = table[Int(px[i])], g: Float = table[Int(px[i + 1])], b: Float = table[Int(px[i + 2])]
                let v: Float = 0.2126 * r + 0.7152 * g + 0.0722 * b
                out[(y / f) * cols + x / f] += v
            }
        }
        return out.map { $0 / Float(f * f) }
    }

    private static func grid(for url: URL, cells: Int) -> (Int, Int)? {
        guard let s = ImageUtils.orientedSize(of: url) else { return nil }
        let (c, r) = ImageUtils.fit(width: s.width * 100, height: s.height * 100, maxSide: cells)
        return (c, r)
    }

    private static func all(_ urls: [URL], cols: Int, rows: Int) -> [[Float]]? {
        var out = [[Float]?](repeating: nil, count: urls.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            autoreleasepool {
                let b = brightness(of: urls[i], cols: cols, rows: rows)
                lock.lock(); out[i] = b; lock.unlock()
            }
        }
        let ok = out.compactMap { $0 }
        return ok.count == urls.count ? ok : nil
    }

    // MARK: with a white sheet

    enum WhiteError: LocalizedError {
        case unreadable, tooBright, tooDark
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The photos of the white sheet can't be read."
            case .tooBright: return "The white sheet is overexposed. Scan it again with the brightness slider lower."
            case .tooDark: return "The photos of the white sheet are too dark."
            }
        }
    }

    /// `white[i]` is the photo of the white sheet under the same LED as photo i, `lights[i]` that LED's direction.
    static func fromWhite(_ white: [URL], lights: [[Double]]) throws -> LightField {
        guard let first = white.first, white.count == lights.count, let (c, r) = grid(for: first, cells: cells),
              let raw = all(white, cols: c, rows: r) else { throw WhiteError.unreadable }
        let n = c * r
        let clipped = raw.reduce(0) { $0 + $1.filter { $0 > 0.96 }.count }
        if Double(clipped) > 0.02 * Double(n * raw.count) { throw WhiteError.tooBright }
        let mid = median(raw.map { $0[(r / 2) * c + c / 2] })
        guard mid > 0.004 else { throw WhiteError.tooDark }
        let e = raw.map { smooth($0, c, r) }
        var f = make(e, lights: lights, cols: c, rows: r, source: .white)
        f.dome = fit(e, lights: lights, cols: c, rows: r)
        return f
    }

    /// Gains that turn the light `e` (of a flat matt surface) into light from far away: brightness ∝ height of the LED.
    private static func make(_ e: [[Float]], lights: [[Double]], cols: Int, rows: Int, source: Source) -> LightField {
        let centre = (rows / 2) * cols + cols / 2
        let k = median(zip(e, lights).map { cells, l -> Float in cells[centre] / Float(max(0.05, l[2])) })
        var spread = 0.0
        var g: [[Float]] = []
        for (cells, l) in zip(e, lights) {
            let want: Float = k * Float(max(0.05, l[2]))
            let mean: Float = cells.reduce(0, +) / Float(cells.count)
            var v: Float = 0
            for c in cells { v += (c - mean) * (c - mean) }
            spread += Double((v / Float(cells.count)).squareRoot() / max(mean, 1e-6))
            g.append(cells.map { c -> Float in
                let f: Float = want / max(c, 1e-5)
                return min(max(f, limits.lowerBound), limits.upperBound)
            })
        }
        return LightField(cols: cols, rows: rows, gain: g, source: source, unevenness: spread / Double(max(1, e.count)))
    }

    private static func median(_ v: [Float]) -> Float { v.isEmpty ? 0 : v.sorted()[v.count / 2] }

    private static func smooth(_ v: [Float], _ c: Int, _ r: Int) -> [Float] {
        var o = v
        for y in 0..<r {
            for x in 0..<c {
                var s: Float = 0, n: Float = 0
                for yy in max(0, y - 1)...min(r - 1, y + 1) { for xx in max(0, x - 1)...min(c - 1, x + 1) { s += v[yy * c + xx]; n += 1 } }
                o[y * c + x] = s / n
            }
        }
        return o
    }

    // MARK: from the photos themselves

    /// Dome model, in units of the distance from the dome's centre to its LEDs.
    struct Dome: Equatable {
        /// half the photo's long side
        var scale: Double
        /// height of the dome's centre above the cloth
        var height: Double
        /// where the middle of the dome is in the photo (−1…1 along the long side)
        var x: Double
        var y: Double

        var v: [Double] { [scale, height, x, y] }
        init(_ v: [Double]) { scale = v[0]; height = v[1]; x = v[2]; y = v[3] }

        static let low = [0.03, -0.25, -0.6, -0.6], high = [1.2, 0.55, 0.6, 0.6]

        /// From the middle of the cloth to an LED in direction `d`: the LEDs are at distance 1 from the dome's centre.
        private func distance(_ d: [Double]) -> Double {
            let z = d[2]
            let q: Double = 1 - height * height * (1 - z * z)
            return height * z + max(0.05, q).squareRoot()
        }

        /// Direction from photo position (px, py), y up, to an LED that is in direction `d` seen from the middle.
        func direction(_ d: [Double], _ px: Double, _ py: Double) -> [Double] {
            let r = distance(d)
            let vx: Double = d[0] * r - (px - x) * scale
            let vy: Double = d[1] * r - (py - y) * scale
            let vz: Double = d[2] * r
            let l: Double = (vx * vx + vy * vy + vz * vz).squareRoot()
            return [vx / l, vy / l, vz / l]
        }

        /// Light on the cloth from an LED in direction `d` at photo position (px, py), y up.
        func light(_ d: [Double], _ px: Double, _ py: Double) -> Double {
            let r = distance(d)
            let lx: Double = d[0] * r, ly: Double = d[1] * r, lz: Double = d[2] * r
            let vx: Double = lx - (px - x) * scale
            let vy: Double = ly - (py - y) * scale
            let q: Double = vx * vx + vy * vy + lz * lz
            let dist: Double = q.squareRoot()
            // the LED looks at the centre of the dome, which is at distance 1 from it
            let towards: Double = vx * lx + vy * ly + lz * (lz - height)
            let facing: Double = max(0.02, towards / dist)
            let e: Double = lz / dist * facing / q
            return max(1e-6, e)
        }
    }

    /// Finds how the LEDs light the picture from the photos alone. Nil when the photos don't look like they were
    /// lit from a dome or from a constant distance.
    static func estimate(_ photos: [URL], lights: [[Double]]) -> LightField? {
        guard let first = photos.first, photos.count == lights.count, photos.count >= 8,
              let (c, r) = grid(for: first, cells: 24), let e = all(photos, cols: c, rows: r),
              let dome = fit(e, lights: lights, cols: c, rows: r) else { return nil }
        let (C, R) = grid(for: first, cells: cells) ?? (c, r)
        if dome.scale == 0 {   // nothing to correct
            return LightField(cols: 1, rows: 1, gain: lights.map { _ in [1] }, source: .even, unevenness: 0)
        }
        let at = positions(C, R)
        var f = make(lights.map { l in at.map { Float(dome.light(l, $0.0, $0.1)) } }, lights: lights, cols: C, rows: R, source: .photos)
        f.dome = dome
        return f
    }

    /// Centres of the cells: −1…1 along the long side, y up.
    private static func positions(_ c: Int, _ r: Int) -> [(Double, Double)] {
        let half = Double(max(c, r)) / 2
        let cx = Double(c) / 2 - 0.5, cy = Double(r) / 2 - 0.5
        var out: [(Double, Double)] = []
        for j in 0..<r {
            let y: Double = (cy - Double(j)) / half
            for i in 0..<c {
                let x: Double = (Double(i) - cx) / half
                out.append((x, y))
            }
        }
        return out
    }

    /// `e[k]`: brightness of photo k in cells. Returns scale 0 when the light is even already.
    static func fit(_ e: [[Float]], lights: [[Double]], cols: Int, rows: Int) -> Dome? {
        let K = e.count, n = cols * rows, at = positions(cols, rows)
        // logarithm of the brightness, where the photo is neither black nor clipped
        var m = [Double](repeating: 0, count: K * n)
        var ok = [Bool](repeating: false, count: K * n)
        for k in 0..<K { for i in 0..<n where e[k][i] > 0.0015 && e[k][i] < 0.95 { m[k * n + i] = Double(log(e[k][i])); ok[k * n + i] = true } }
        let used = (0..<n).filter { i in (0..<K).filter { ok[$0 * n + i] }.count * 2 > K }
        guard used.count > n / 3 else { return nil }

        /// Takes out what doesn't depend on the light's position: the cloth (the same in every photo) and the
        /// strength of each LED (the same all over a photo). `w` holds a weight for each value.
        func centred(_ v: [Double], _ w: [Double]) -> [Double] {
            var o = v
            for _ in 0..<2 {
                for i in used {
                    var s = 0.0, t = 0.0
                    for k in 0..<K { s += w[k * n + i] * o[k * n + i]; t += w[k * n + i] }
                    if t > 0 { s /= t; for k in 0..<K { o[k * n + i] -= s } }
                }
                for k in 0..<K {
                    var s = 0.0, t = 0.0
                    for i in used { s += w[k * n + i] * o[k * n + i]; t += w[k * n + i] }
                    if t > 0 { s /= t; for i in used { o[k * n + i] -= s } }
                }
            }
            return o
        }
        func model(_ d: Dome) -> [Double] {
            var o = [Double](repeating: 0, count: K * n)
            o.withUnsafeMutableBufferPointer { b in
                let p = b.baseAddress!
                DispatchQueue.concurrentPerform(iterations: K) { k in for i in used { p[k * n + i] = log(d.light(lights[k], at[i].0, at[i].1)) } }
            }
            return o
        }
        let base = ok.map { $0 ? 1.0 : 0 }
        func rms(_ r: [Double], _ w: [Double]) -> Double {
            var s = 0.0, t = 0.0
            for i in r.indices { s += w[i] * r[i] * r[i]; t += w[i] }
            return t > 0 ? (s / t).squareRoot() : 0
        }

        let before = rms(centred(m, base), base)
        if before < 0.02 { return Dome([0, 0, 0, 0]) }
        var best: (Double, Dome)?
        for start in [0.15, 0.45] {
            var q = [start, 0.1, 0, 0], w = base, damp = 1e-3
            func residual(_ q: [Double]) -> [Double] {
                let f = model(Dome(q))
                return centred(zip(m, f).map { $0 - $1 }, w)
            }
            var r = residual(q), cost = rms(r, w)
            for step in 0..<24 {
                // a shiny thread, a sphere or a shadow must not steer the fit
                if step % 4 == 3 {
                    let s = max(0.02, 1.5 * rms(r, w))
                    for i in w.indices {
                        let u: Double = r[i] / s
                        w[i] = base[i] / (1 + u * u)
                    }
                    r = residual(q); cost = rms(r, w)
                }
                var jac: [[Double]] = []
                for j in 0..<4 {
                    var p = q; let h = 1e-3; p[j] += h
                    jac.append(zip(residual(p), r).map { ($0 - $1) / h })
                }
                var a = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4), g = [Double](repeating: 0, count: 4)
                for i in w.indices where w[i] > 0 {
                    for x in 0..<4 {
                        let k: Double = w[i] * jac[x][i]
                        g[x] -= k * r[i]
                        for y in 0...x { a[x][y] += k * jac[y][i] }
                    }
                }
                for x in 0..<4 { for y in 0..<x { a[y][x] = a[x][y] } }
                var moved = false
                for _ in 0..<5 {
                    var b = a
                    for x in 0..<4 { b[x][x] = b[x][x] * (1 + damp) + 1e-9 }
                    guard let inv = LinAlg.invert(b) else { break }
                    let p = (0..<4).map { x -> Double in
                        var v = q[x]
                        for y in 0..<4 { v += inv[x][y] * g[y] }
                        return min(max(v, Dome.low[x]), Dome.high[x])
                    }
                    let t = residual(p), tc = rms(t, w)
                    if tc < cost { moved = cost - tc > 1e-6; q = p; r = t; cost = tc; damp = max(1e-7, damp / 4); break }
                    damp *= 6
                }
                if !moved && step % 4 != 2 { if step > 8 { break } }
            }
            let c = rms(centred(zip(m, model(Dome(q))).map { $0 - $1 }, base), base)
            if best == nil || c < best!.0 { best = (c, Dome(q)) }
        }
        guard let (after, dome) = best else { return nil }
        #if DEBUG
        print(String(format: "[light] uneven %.3f, after the model %.3f; scale %.3f height %.3f middle %.2f %.2f", before, after, dome.scale, dome.height, dome.x, dome.y))
        #endif
        // it must explain most of the differences, with a dome that is possible
        let stuck = zip(dome.v, zip(Dome.low, Dome.high)).contains { $0 <= $1.0 + 1e-4 || $0 >= $1.1 - 1e-4 }
        return after < 0.6 * before && !stuck ? dome : nil
    }
}

extension LightField {
    /// The best correction there is for these photos, and one line that says which. `white`: the photos of a white
    /// sheet under the same LEDs, in the same order.
    static func best(_ photos: [URL], lights: [[Double]], white: [URL]?) -> (field: LightField?, note: String) {
        var problem = ""
        if let white {
            do { return (try fromWhite(white, lights: lights), "Light evened out with your white sheet.") } catch {
                problem = error.localizedDescription + " "
            }
        }
        guard let f = estimate(photos, lights: lights) else {
            return (nil, problem + "The light could not be evened out: these photos don't show clearly how it falls.")
        }
        return (f, problem + (f.source == .even ? "The light was even already." : "Light evened out, worked out from the photos."))
    }
}
