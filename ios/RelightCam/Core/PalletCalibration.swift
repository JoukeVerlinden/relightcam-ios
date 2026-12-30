import Foundation

/// Scale and colour from the calibration pallet: a black hand tool that is pushed into the dome, with two
/// checkered marks 50 mm apart at its tip and a card with 12 colour patches behind them. Foundation only, so
/// the maths also compiles and runs outside Apple's platforms (tools/pallet_test.swift).
enum PalletLayout {
    /// distance between the centres of the two marks
    static let markDistanceMM = 50.0
    static let patchSideMM = 12.4
    static let patchPitchMM = 13.4
    /// centre of the card, seen from the point halfway between the marks (x to the right mark, y to the tip)
    static let cardCentreMM = (x: 0.0, y: -54.2)
    static let columns = 4
    static let names = ["paper white", "light grey", "mid grey", "black", "red", "orange", "yellow", "green",
                        "blue", "cyan", "magenta", "brown"]
    static var patchCount: Int { names.count }
    /// first row, from white to black
    static let neutrals = 0..<4

    /// centre of patch i in mm, same axes as `cardCentreMM`
    static func patchCentreMM(_ i: Int) -> (x: Double, y: Double) {
        (cardCentreMM.x + (Double(i % columns) - 1.5) * patchPitchMM,
         cardCentreMM.y + (1 - Double(i / columns)) * patchPitchMM)
    }
}

/// Position of the pallet in a photo, from its two marks. Points are photo pixels, y down.
struct PalletPose: Equatable {
    /// mark on the side of the hook (left, seen from above with the tip pointing up)
    var left: [Double]
    var right: [Double]

    var markDistancePX: Double { hypot(right[0] - left[0], right[1] - left[1]) }
    var mmPerPixel: Double { PalletLayout.markDistanceMM / markDistancePX }
    var isValid: Bool { markDistancePX.isFinite && markDistancePX >= 20 }

    /// mm on the pallet (x to the right mark, y to the tip, origin between the marks) → photo pixel
    func pixel(x: Double, y: Double) -> [Double] {
        let s = markDistancePX / PalletLayout.markDistanceMM
        let ux = (right[0] - left[0]) / markDistancePX, uy = (right[1] - left[1]) / markDistancePX
        // photo y points down, so the direction of the tip is (uy, -ux)
        return [(left[0] + right[0]) / 2 + s * (x * ux + y * uy),
                (left[1] + right[1]) / 2 + s * (x * uy - y * ux)]
    }

    /// corners of patch i; `fraction` 1 = the whole patch
    func patchCorners(_ i: Int, fraction: Double = 1) -> [[Double]] {
        let c = PalletLayout.patchCentreMM(i), h = PalletLayout.patchSideMM / 2 * fraction
        return [(-h, h), (h, h), (h, -h), (-h, -h)].map { pixel(x: c.x + $0.0, y: c.y + $0.1) }
    }

    var swapped: PalletPose { PalletPose(left: right, right: left) }
}

/// Colours the patches should have: measured with a spectrophotometer (CIELAB, D50, 2°), or read from an
/// earlier scan, which makes scans comparable with each other but says nothing about the true colour.
struct CardReference: Codable, Equatable {
    var name: String
    var measured: Bool
    var lab: [[Double]]

    enum ParseError: LocalizedError, Equatable {
        case noColumns
        case missing([Int])
        case range(Int)
        case greysOutOfOrder

        var errorDescription: String? {
            switch self {
            case .noColumns:
                return "The file needs a header with the columns vlakje, gemeten_L, gemeten_a and gemeten_b (or patch, L, a and b)."
            case .missing(let p):
                return "No measured L, a and b for patch \(p.map(String.init).joined(separator: ", "))."
            case .range(let p):
                return "Patch \(p) has values outside L 0…100 or a, b −128…128."
            case .greysOutOfOrder:
                return "Patches 1 to 4 should run from white to black, but their L values don't. Are the rows in the right order?"
            }
        }
    }

    /// CSV with one row per patch. Accepts commas, or semicolons or tabs with decimal commas (Excel in
    /// Dutch or French), a byte-order mark and Windows line ends.
    static func parse(csv: String, name: String) throws -> CardReference {
        let rows = csv.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let head = rows.first else { throw ParseError.noColumns }
        let sep: Character = head.contains(";") ? ";" : head.contains("\t") ? "\t" : ","
        func cells(_ r: String) -> [String] {
            r.split(separator: sep, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
        }
        let names = cells(head).map { $0.lowercased() }
        func column(_ options: [String]) -> Int? { options.lazy.compactMap { names.firstIndex(of: $0) }.first }
        guard let cp = column(["vlakje", "patch"]), let cl = column(["gemeten_l", "l", "l*"]),
              let ca = column(["gemeten_a", "a", "a*"]), let cb = column(["gemeten_b", "b", "b*"]) else {
            throw ParseError.noColumns
        }
        func number(_ s: String) -> Double? {
            let t = sep == "," ? s : s.replacingOccurrences(of: ",", with: ".")
            return Double(t.replacingOccurrences(of: "−", with: "-")).flatMap { $0.isFinite ? $0 : nil }
        }
        var lab = [[Double]?](repeating: nil, count: PalletLayout.patchCount)
        for r in rows.dropFirst() {
            let c = cells(r)
            guard c.count > max(cp, cl, ca, cb), let p = Int(c[cp]), (1...lab.count).contains(p),
                  let l = number(c[cl]), let a = number(c[ca]), let b = number(c[cb]) else { continue }
            guard (0...100).contains(l), abs(a) <= 128, abs(b) <= 128 else { throw ParseError.range(p) }
            lab[p - 1] = [l, a, b]
        }
        let missing = lab.indices.filter { lab[$0] == nil }.map { $0 + 1 }
        guard missing.isEmpty else { throw ParseError.missing(missing) }
        let full = lab.compactMap { $0 }
        let greys = PalletLayout.neutrals.map { full[$0][0] }
        guard zip(greys, greys.dropFirst()).allSatisfy({ $0 > $1 }) else { throw ParseError.greysOutOfOrder }
        return CardReference(name: name, measured: true, lab: full)
    }

    /// The patches of one scan as the reference for later scans. The photo's exposure is arbitrary, so the
    /// colours are scaled until the paper white reflects 90 %.
    static func fromScan(_ observed: [[Double]], name: String) -> CardReference {
        let y = max(ColorMath.luminance(observed[0]), 1e-6)
        return CardReference(name: name, measured: false,
                             lab: observed.map { ColorMath.lab(linear: $0.map { v in v * 0.9 / y }) })
    }
}

/// Everything the pallet gives a scan. Optional parts stay nil until there is a card reference.
struct PalletCalibration: Codable, Equatable {
    /// marks in full-size photo pixels
    var left: [Double]
    var right: [Double]
    /// mm per pixel of the full-size photos
    var mmPerPixel: Double
    /// mean colour of each patch, linear sRGB 0…1
    var observed: [[Double]]
    /// photos averaged for the colours
    var photosUsed: Int
    var fit: ColorFit?
    var reference: CardReference?
    /// name of the scan with the pallet, when this scan took its calibration over
    var takenFrom: String?
    var date: Date

    var pose: PalletPose { PalletPose(left: left, right: right) }

    /// The patches as a table, to report the colour error of a scan. Linear RGB, Lab D50, ΔE00.
    var csv: String {
        var s = "patch,name,photo_R,photo_G,photo_B,reference_L,reference_a,reference_b,deltaE00_uncorrected,deltaE00_corrected\n"
        for (i, rgb) in observed.enumerated() {
            var cells = ["\(i + 1)", PalletLayout.names[i]] + rgb.map { String(format: "%.5f", $0) }
            cells += reference?.lab[i].map { String(format: "%.2f", $0) } ?? ["", "", ""]
            cells += fit.map { [String(format: "%.2f", $0.deltaEBefore[i]), String(format: "%.2f", $0.deltaE[i])] } ?? ["", ""]
            s += cells.joined(separator: ",") + "\n"
        }
        return s
    }
}

/// Camera settings that decide whether a calibration also holds for another scan.
struct CaptureSetup: Codable, Equatable {
    var width: Int
    var height: Int
    var zoom: Double?
    /// device white balance gains: red, green, blue
    var whiteBalance: [Double]?

    /// same photo size and zoom; the phone must also hang at the same height, which can't be checked
    func sameScale(as o: CaptureSetup) -> Bool {
        guard let a = zoom, let b = o.zoom else { return false }
        return width == o.width && height == o.height && (a - b).magnitude < 0.01
    }

    func sameColour(as o: CaptureSetup) -> Bool {
        guard let a = whiteBalance, let b = o.whiteBalance, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { ($0 - $1).magnitude <= 0.01 * $1.magnitude }
    }
}

/// Colour correction: `matrix` × (linear sRGB of the photos)^`tone` = colours as in the reference, at the photo's
/// own exposure. The exponent undoes the contrast that the camera adds, which a matrix alone can't.
struct ColorFit: Codable, Equatable {
    var matrix: [[Double]]
    var tone: Double
    /// ΔE00 of each patch, corrected with a fit on the other 11 patches
    var deltaE: [Double]
    /// ΔE00 of each patch without colour correction, only matched in exposure
    var deltaEBefore: [Double]

    var median: Double { Self.median(deltaE) }
    var worst: Double { deltaE.max() ?? 0 }
    var medianBefore: Double { Self.median(deltaEBefore) }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    enum FitError: LocalizedError, Equatable {
        case greysOutOfOrder, overexposed, tooDark, degenerate

        var errorDescription: String? {
            switch self {
            case .greysOutOfOrder: return "The grey row doesn't run from white to black here. Check that the two marks sit on the checkered corners."
            case .overexposed: return "The white patch is overexposed, so the colours can't be corrected. Lower the brightness and capture again."
            case .tooDark: return "The colour card is too dark in these photos."
            case .degenerate: return "The patches don't differ enough in colour. Check the position of the marks."
            }
        }
    }

    /// linear value from which the white patch counts as overexposed
    static let clipped = 0.97

    /// Problems that make a colour fit meaningless.
    static func check(_ observed: [[Double]]) throws {
        let y = PalletLayout.neutrals.map { ColorMath.luminance(observed[$0]) }
        guard zip(y, y.dropFirst()).allSatisfy({ $0 > $1 * 1.05 }) else { throw FitError.greysOutOfOrder }
        guard (observed[0].max() ?? 1) < clipped else { throw FitError.overexposed }
        guard y[0] > 0.02 else { throw FitError.tooDark }
    }

    static func fit(observed: [[Double]], reference: CardReference) throws -> ColorFit {
        try check(observed)
        let all = Array(observed.indices)
        guard let best = search(observed, reference.lab, all) else { throw FitError.degenerate }
        var dE: [Double] = []
        for i in all {
            guard let part = search(observed, reference.lab, all.filter { $0 != i }) else { throw FitError.degenerate }
            dE.append(difference(observed[i], reference.lab[i], part))
        }
        let whiteIn = ColorMath.luminance(observed[0])
        let gain = ColorMath.luminance(ColorMath.linear(lab: reference.lab[0])) / whiteIn
        let before = all.map { i in
            ColorMath.deltaE00(ColorMath.lab(linear: observed[i].map { $0 * gain }), reference.lab[i])
        }
        // keep the photo's exposure: the paper white stays as bright as it was
        let whiteOut = ColorMath.luminance(correct(observed[0], best.matrix, best.tone))
        guard whiteOut > 1e-6 else { throw FitError.degenerate }
        let k = whiteIn / whiteOut
        return ColorFit(matrix: best.matrix.map { $0.map { $0 * k } }, tone: best.tone, deltaE: dE, deltaEBefore: before)
    }

    func apply(_ rgb: [Double]) -> [Double] { Self.correct(rgb, matrix, tone) }

    private static func correct(_ rgb: [Double], _ m: [[Double]], _ tone: Double) -> [Double] {
        ColorMath.apply(m, rgb.map { pow(max($0, 0), tone) })
    }

    private static func difference(_ rgb: [Double], _ lab: [Double], _ f: (matrix: [[Double]], tone: Double)) -> Double {
        ColorMath.deltaE00(ColorMath.lab(linear: correct(rgb, f.matrix, f.tone)), lab)
    }

    /// The exponent, with its best matrix, that gives the smallest colour differences on the patches in `idx`.
    private static func search(_ obs: [[Double]], _ lab: [[Double]], _ idx: [Int]) -> (matrix: [[Double]], tone: Double)? {
        let target = lab.map { ColorMath.linear(lab: $0) }
        var best: (matrix: [[Double]], tone: Double)?
        var lowest = Double.infinity
        func attempt(_ tone: Double) {
            guard let m = solve(obs.map { $0.map { pow(max($0, 0), tone) } }, target, idx) else { return }
            var sum = 0.0
            for i in idx {
                let d = difference(obs[i], lab[i], (m, tone))
                sum += d * d
            }
            if sum < lowest { lowest = sum; best = (m, tone) }
        }
        for i in 0...20 { attempt(0.5 + 0.05 * Double(i)) }      // 0.5 … 1.5
        guard let coarse = best?.tone else { return nil }
        for i in -4...4 where i != 0 { attempt(coarse + 0.01 * Double(i)) }
        return best
    }

    /// Weighted least squares for a 3×3 matrix M with M·observed ≈ target. Dark patches weigh more, because
    /// the same difference in light is more visible there (lightness goes with the cube root of luminance).
    private static func solve(_ obs: [[Double]], _ target: [[Double]], _ idx: [Int]) -> [[Double]]? {
        var a = [[Double]](repeating: [0, 0, 0], count: 3), b = a
        for i in idx {
            let w = pow(max(ColorMath.luminance(target[i]), 0) + 0.02, -4.0 / 3)
            for r in 0..<3 {
                for c in 0..<3 {
                    a[r][c] += w * obs[i][r] * obs[i][c]
                    b[r][c] += w * target[i][r] * obs[i][c]
                }
            }
        }
        guard let inv = ColorMath.inverse(a) else { return nil }
        var out = [[Double]](repeating: [0, 0, 0], count: 3)
        for r in 0..<3 {
            for c in 0..<3 {
                for k in 0..<3 { out[r][c] += b[r][k] * inv[k][c] }
            }
        }
        return out
    }
}

enum ColorMath {
    static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encode(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    static func luminance(_ rgb: [Double]) -> Double { 0.2126729 * rgb[0] + 0.7151522 * rgb[1] + 0.0721750 * rgb[2] }

    static func apply(_ m: [[Double]], _ v: [Double]) -> [Double] {
        m.map { $0[0] * v[0] + $0[1] * v[1] + $0[2] * v[2] }
    }

    static func inverse(_ m: [[Double]]) -> [[Double]]? {
        func cof(_ r: Int, _ c: Int) -> Double {
            let r1 = (r + 1) % 3, r2 = (r + 2) % 3, c1 = (c + 1) % 3, c2 = (c + 2) % 3
            return m[r1][c1] * m[r2][c2] - m[r1][c2] * m[r2][c1]
        }
        let det = (0..<3).reduce(0) { $0 + m[0][$1] * cof(0, $1) }
        let size = (m[0][0] * m[1][1] * m[2][2]).magnitude
        guard det.isFinite, det.magnitude > 1e-9 * size, size > 0 else { return nil }
        return (0..<3).map { r in (0..<3).map { c in cof(c, r) / det } }
    }

    // linear sRGB (D65) → XYZ adapted to D50 (Bradford), and back
    private static let toXYZ50 = [[0.4360747, 0.3850649, 0.1430804],
                                  [0.2225045, 0.7168786, 0.0606169],
                                  [0.0139322, 0.0971045, 0.7141733]]
    private static let fromXYZ50 = inverse(toXYZ50)!
    private static let white50 = [0.96422, 1.0, 0.82521]

    /// CIELAB (D50) of a linear sRGB colour
    static func lab(linear rgb: [Double]) -> [Double] {
        let f = zip(apply(toXYZ50, rgb), white50).map { v, w -> Double in
            let t = v / w
            return t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116
        }
        return [116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2])]
    }

    static func linear(lab: [Double]) -> [Double] {
        let fy = (lab[0] + 16) / 116
        let f = [fy + lab[1] / 500, fy, fy - lab[2] / 200]
        let xyz = (0..<3).map { i -> Double in
            let cube = f[i] * f[i] * f[i]
            let t = cube > 216.0 / 24389 ? cube : (116 * f[i] - 16) * 27 / 24389
            return t * white50[i]
        }
        return apply(fromXYZ50, xyz)
    }

    /// CIEDE2000 colour difference (Sharma, Wu & Dalal, 2005)
    static func deltaE00(_ p: [Double], _ q: [Double]) -> Double {
        let rad = Double.pi / 180
        let c1 = hypot(p[1], p[2]), c2 = hypot(q[1], q[2])
        let cm7 = pow((c1 + c2) / 2, 7)
        let g = 0.5 * (1 - (cm7 / (cm7 + pow(25, 7))).squareRoot())
        let a1 = (1 + g) * p[1], a2 = (1 + g) * q[1]
        let C1 = hypot(a1, p[2]), C2 = hypot(a2, q[2])
        func hue(_ a: Double, _ b: Double) -> Double {
            if a == 0 && b == 0 { return 0 }
            let h = atan2(b, a) / rad
            return h < 0 ? h + 360 : h
        }
        let h1 = hue(a1, p[2]), h2 = hue(a2, q[2])
        let dL = q[0] - p[0], dC = C2 - C1
        var dh = 0.0, hm = h1 + h2
        if C1 * C2 != 0 {
            dh = h2 - h1
            if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
            if (h1 - h2).magnitude <= 180 { hm = (h1 + h2) / 2 } else { hm = (h1 + h2 + (h1 + h2 < 360 ? 360 : -360)) / 2 }
        }
        let dH = 2 * (C1 * C2).squareRoot() * sin(dh / 2 * rad)
        let Lm = (p[0] + q[0]) / 2, Cm = (C1 + C2) / 2
        let t = 1 - 0.17 * cos((hm - 30) * rad) + 0.24 * cos(2 * hm * rad) + 0.32 * cos((3 * hm + 6) * rad)
            - 0.20 * cos((4 * hm - 63) * rad)
        let l50 = (Lm - 50) * (Lm - 50)
        let sl = 1 + 0.015 * l50 / (20 + l50).squareRoot(), sc = 1 + 0.045 * Cm, sh = 1 + 0.015 * Cm * t
        let Cm7 = pow(Cm, 7)
        let rt = -2 * (Cm7 / (Cm7 + pow(25, 7))).squareRoot() * sin(60 * exp(-pow((hm - 275) / 25, 2)) * rad)
        let x = dL / sl, y = dC / sc, z = dH / sh
        return max(0, x * x + y * y + z * z + rt * y * z).squareRoot()
    }
}

/// Reads the patches from decoded photos.
enum PalletReader {
    /// LEDs lower than this throw the shadow of the pallet's handle on the card
    static let minElevation = 40.0
    static let decodeTable: [Double] = (0..<256).map { ColorMath.decode(Double($0) / 255) }

    /// Which photos to average for the colours: lit from at least 40° above the cloth, or when there are fewer
    /// than four of those, all of them.
    static func framesForColour(_ directions: [(index: Int, dir: [Double])]) -> (indices: [Int], highOnly: Bool) {
        let z = sin(minElevation * .pi / 180)
        let high = directions.filter { $0.dir[2] >= z }.map(\.index)
        return high.count >= 4 ? (high, true) : (directions.map(\.index), false)
    }

    /// Mean linear RGB of the middle half of each patch, in one RGBX8 photo. `pose` is in pixels of this photo.
    /// Returns nil when a patch lies outside the photo.
    static func patches(rgba: [UInt8], width: Int, height: Int, pose: PalletPose) -> [[Double]]? {
        guard pose.isValid, rgba.count >= width * height * 4 else { return nil }
        let n = 24
        let half = PalletLayout.patchSideMM / 4
        var out: [[Double]] = []
        for i in 0..<PalletLayout.patchCount {
            let c = PalletLayout.patchCentreMM(i)
            var sum = [0.0, 0.0, 0.0]
            for iy in 0..<n {
                for ix in 0..<n {
                    let p = pose.pixel(x: c.x + half * (2 * (Double(ix) + 0.5) / Double(n) - 1),
                                       y: c.y + half * (2 * (Double(iy) + 0.5) / Double(n) - 1))
                    guard p[0] >= 0, p[1] >= 0, p[0] < Double(width), p[1] < Double(height) else { return nil }
                    let o = (Int(p[1]) * width + Int(p[0])) * 4
                    for k in 0..<3 { sum[k] += decodeTable[Int(rgba[o + k])] }
                }
            }
            out.append(sum.map { $0 / Double(n * n) })
        }
        return out
    }
}

/// Applies a colour fit to whole photos: sRGB bytes → linear → tone and matrix → sRGB 0…1, in separate channels.
struct ColorCorrector {
    private let m: [Float]
    private let decode: [Float]
    private let tone: Float
    private static let steps = 4096
    private static let encode: [Float] = (0...steps).map { Float(ColorMath.encode(Double($0) / Double(steps))) }

    /// nil: the colours stay as they are (for evening out the light only)
    init(_ fit: ColorFit?) {
        m = fit?.matrix.flatMap { $0.map(Float.init) } ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let t = fit?.tone ?? 1
        tone = Float(t)
        decode = PalletReader.decodeTable.map { Float(pow($0, t)) }
    }

    /// `planes` holds all red values, then all green, then all blue. `gain`: factors for linear light on a grid of
    /// `cols` × `rows` cells over the photo (see LightField). `linear`: leave the result as linear light.
    func apply(rgba: UnsafePointer<UInt8>, width: Int, height: Int, planes: UnsafeMutablePointer<Float>,
               gain: [Float]? = nil, cols: Int = 1, rows: Int = 1, linear: Bool = false) {
        let count = width * height, chunk = 32
        let grid = gain.map { g in tone == 1 ? g : g.map { powf($0, tone) } }
        // for each column: the cell to the left of it, and how far it is towards the next one
        let across: [(Int, Float)] = (0..<width).map { x in
            let at: Float = (Float(x) + 0.5) / Float(width) * Float(cols) - 0.5
            let p: Float = max(0, min(Float(cols - 1), at))
            let i = min(Int(p), max(0, cols - 2))
            return (i, p - Float(i))
        }
        DispatchQueue.concurrentPerform(iterations: (height + chunk - 1) / chunk) { part in
            var line = [Float](repeating: 1, count: cols + 1)
            m.withUnsafeBufferPointer { m in
                decode.withUnsafeBufferPointer { dec in
                    Self.encode.withUnsafeBufferPointer { enc in
                        let top = Float(Self.steps)
                        for y in (part * chunk)..<min(height, (part + 1) * chunk) {
                            if let grid {
                                let at: Float = (Float(y) + 0.5) / Float(height) * Float(rows) - 0.5
                                let p: Float = max(0, min(Float(rows - 1), at))
                                let j = min(Int(p), max(0, rows - 2)), t = p - Float(j), k = min(j + 1, rows - 1)
                                for c in 0..<cols { 
                                    let up: Float = grid[j * cols + c], low: Float = grid[k * cols + c]
                                    line[c] = up + (low - up) * t
                                }
                                line[cols] = line[cols - 1]
                            }
                            for x in 0..<width {
                                let i = y * width + x
                                let r = dec[Int(rgba[i * 4])], g = dec[Int(rgba[i * 4 + 1])], b = dec[Int(rgba[i * 4 + 2])]
                                var f: Float = 1
                                if grid != nil { let (a, t) = across[x]; f = line[a] + (line[a + 1] - line[a]) * t }
                                for c in 0..<3 {
                                    let mr: Float = m[c * 3] * r, mg: Float = m[c * 3 + 1] * g, mb: Float = m[c * 3 + 2] * b
                                    let v: Float = (mr + mg + mb) * f
                                    if linear { planes[c * count + i] = max(0, v); continue }
                                    if v > 1, grid != nil {   // brighter than the photo could hold
                                        planes[c * count + i] = 1.055 * powf(min(v, 16), 1 / 2.4) - 0.055
                                        continue
                                    }
                                    let q = max(0, min(1, v)) * top
                                    let j = min(Int(q), Self.steps - 1)
                                    let e0: Float = enc[j], e1: Float = enc[j + 1]
                                    planes[c * count + i] = e0 + (e1 - e0) * (q - Float(j))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
