// Calibration pallet: scale from the two marks, colours from the 12 patches. Runs on macOS and Linux.
//   mkdir -p /tmp/pt && cp tools/pallet_test.swift /tmp/pt/main.swift &&
//   swiftc -O RelightCam/Core/PalletCalibration.swift /tmp/pt/main.swift -o /tmp/pt/test && /tmp/pt/test
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}
func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { (a - b).magnitude <= tol }
func f(_ v: Double, _ d: Int = 2) -> String { String(format: "%.\(d)f", v) }

// MARK: 1. Geometry

let upright = PalletPose(left: [1000, 800], right: [1500, 800])
check(near(upright.mmPerPixel, 0.1, 1e-12), "scale: marks 500 px apart = 0.1 mm per pixel")
let white = upright.pixel(x: PalletLayout.patchCentreMM(0).x, y: PalletLayout.patchCentreMM(0).y)
// CAD (handpalet.py): card centre 58.2 mm behind the tip, marks 4 mm behind it, white on the hook side
check(near(white[0], 1250 - 201, 1e-9) && near(white[1], 800 + 542 - 134, 1e-9), "patch 1 sits below the left mark when the tip points up")
let down = PalletPose(left: [500, 100], right: [500, 600])     // turned 90° clockwise: the tip points right
let w90 = down.pixel(x: PalletLayout.patchCentreMM(0).x, y: PalletLayout.patchCentreMM(0).y)
check(near(w90[0], 500 - 408, 1e-9) && near(w90[1], 350 - 201, 1e-9), "same after turning the pallet 90°")
check(!PalletPose(left: [5, 5], right: [5, 5]).isValid, "marks on top of each other are refused")

// MARK: 2. Colour maths

let sharma: [([Double], [Double], Double)] = [
    ([50, 2.6772, -79.7751], [50, 0, -82.7485], 2.0425), ([50, 3.1571, -77.2803], [50, 0, -82.7485], 2.8615),
    ([50, 2.8361, -74.0200], [50, 0, -82.7485], 3.4412), ([50, 2.5, 0], [50, 0, -2.5], 4.3065),
    ([50, 2.5, 0], [73, 25, -18], 27.1492), ([60.2574, -34.0099, 36.2677], [60.4626, -34.1751, 39.4387], 1.2644),
    ([22.7233, 20.0904, -46.6940], [23.0331, 14.9730, -42.5619], 2.0373), ([2.0776, 0.0795, -1.1350], [0.9033, -0.0636, -0.5514], 0.9082),
]
check(sharma.allSatisfy { near(ColorMath.deltaE00($0.0, $0.1), $0.2, 1e-4) && near(ColorMath.deltaE00($0.1, $0.0), $0.2, 1e-4) },
      "ΔE00 matches 8 published pairs (Sharma et al., 2005), both ways round")
let red = ColorMath.lab(linear: [1, 0, 0])
check(near(red[0], 54.29, 0.02) && near(red[1], 80.81, 0.02) && near(red[2], 69.89, 0.02), "sRGB red = Lab D50 54.29 80.81 69.89")
let back = ColorMath.linear(lab: ColorMath.lab(linear: [0.31, 0.02, 0.77]))
check(near(back[0], 0.31, 1e-9) && near(back[1], 0.02, 1e-9) && near(back[2], 0.77, 1e-9), "RGB → Lab → RGB gives the same colour")

// MARK: 3. The CSV with measured values

let targets = ["ffffff", "c8c8c8", "777777", "232323", "b03a3a", "d9812f", "e6c32e", "4a9150", "34489a", "1f8aa6", "b85490", "75543f"]
    .map { h -> [Double] in (0..<3).map { k in Double(Int(h.dropFirst(k * 2).prefix(2), radix: 16)!) / 255 } }
// a print never has the target colours: duller, slightly yellow paper
let printed = targets.map { t in zip(t.map(ColorMath.decode), [0.86, 0.85, 0.79]).map { 0.03 + 0.92 * $0 * $1 } }
let printedLab = printed.map { ColorMath.lab(linear: $0) }
func csv(_ sep: String, comma: Bool, end: String = "\n", skip: Int? = nil) -> String {
    (["vlakje", "rij", "kolom", "naam", "doel_sRGB", "gemeten_L", "gemeten_a", "gemeten_b"].joined(separator: sep) + end)
        + printedLab.enumerated().map { i, l in
            let v = i == skip ? ["", "", ""] : l.map { comma ? f($0, 3).replacingOccurrences(of: ".", with: ",") : f($0, 3) }
            return (["\(i + 1)", "\(i / 4 + 1)", "\(i % 4 + 1)", "x", "#000000"] + v).joined(separator: sep)
        }.joined(separator: end) + end
}
func parseError(_ s: String) -> CardReference.ParseError? {
    do { _ = try CardReference.parse(csv: s, name: "t"); return nil } catch { return error as? CardReference.ParseError }
}
let ref = try CardReference.parse(csv: csv(",", comma: false), name: "card")
check(ref.measured && ref.lab.count == 12 && near(ref.lab[5][1], printedLab[5][1], 1e-3), "CSV with commas")
check((try? CardReference.parse(csv: "\u{FEFF}" + csv(";", comma: true, end: "\r\n"), name: "card")) == ref, "CSV from Excel in Dutch: semicolons, decimal commas, BOM, CRLF")
check(parseError(csv(";", comma: true, skip: 6)) == .missing([7]), "a patch without values is named")
check(parseError("a photo\nof a cat") == .noColumns, "another file is refused")
check(parseError("patch,L,a,b\n" + (1...12).map { "\($0),\($0 * 5),0,0" }.joined(separator: "\n")) == .greysOutOfOrder, "rows in the wrong order are refused")
check(parseError(csv(",", comma: false).replacingOccurrences(of: "\n3,", with: "\n3,1,3,x,#,250,0,0\n99,")) == .range(3), "impossible values are refused")

// MARK: 4. A synthetic photo: turned pallet, colour cast, noise, blur-free edges

struct RNG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }
var rng = RNG(s: 7)
let W = 1600, H = 1200
/// what the camera makes of a colour: crosstalk and a warm cast, at 80 % exposure
let camera = [[0.86, 0.10, 0.02], [0.07, 0.72, 0.05], [0.01, 0.09, 0.52]]
func photo(_ pose: PalletPose, colours: [[Double]], gain: Double = 0.8, cast: [[Double]] = camera, contrast: Double = 1, noise: Double = 1.5) -> [UInt8] {
    var px = [UInt8](repeating: 255, count: W * H * 4)
    let s = pose.markDistancePX / 50, ux = (pose.right[0] - pose.left[0]) / pose.markDistancePX, uy = (pose.right[1] - pose.left[1]) / pose.markDistancePX
    let mx = (pose.left[0] + pose.right[0]) / 2, my = (pose.left[1] + pose.right[1]) / 2
    for y in 0..<H {
        for x in 0..<W {
            let dx = (Double(x) + 0.5 - mx) / s, dy = (Double(y) + 0.5 - my) / s
            let u = dx * ux + dy * uy, v = dx * uy - dy * ux
            var c = [0.02, 0.02, 0.02]
            for i in 0..<12 {
                let p = PalletLayout.patchCentreMM(i)
                if (u - p.x).magnitude <= 6.2 && (v - p.y).magnitude <= 6.2 { c = colours[i] }
            }
            let l = ColorMath.apply(cast, c).map { pow($0 * gain, contrast) }
            for k in 0..<3 {
                let n = Double.random(in: -noise...noise, using: &rng) + Double.random(in: -noise...noise, using: &rng)
                px[(y * W + x) * 4 + k] = UInt8(max(0, min(255, ColorMath.encode(max(0, min(1, l[k]))) * 255 + n + 0.5)))
            }
        }
    }
    return px
}
let a = 27 * Double.pi / 180
let pose = PalletPose(left: [620, 420], right: [620 + 450 * cos(a), 420 + 450 * sin(a)])
let img = photo(pose, colours: printed)
let seen = PalletReader.patches(rgba: img, width: W, height: H, pose: pose)!
let fit = try ColorFit.fit(observed: seen, reference: ref)
print("      measured card: median ΔE00 \(f(fit.medianBefore)) → \(f(fit.median)), worst \(f(fit.worst)) (each patch left out of its own fit)")
check(fit.medianBefore > 5 && fit.median < 1 && fit.worst < 2, "colour cast corrected")
let wOut = ColorMath.luminance(fit.apply(seen[0])), wIn = ColorMath.luminance(seen[0])
check(near(wOut / wIn, 1, 1e-9), "exposure stays: the white patch is as bright as before")

// phone cameras add contrast: a tone curve on top of the cast
for g in [0.85, 1.3] {
    let o = PalletReader.patches(rgba: photo(pose, colours: printed, contrast: g), width: W, height: H, pose: pose)!
    let r = try ColorFit.fit(observed: o, reference: ref)
    print("      camera contrast \(g): median ΔE00 \(f(r.medianBefore)) → \(f(r.median)), worst \(f(r.worst)), exponent \(f(r.tone))")
    check(r.median < 1 && r.worst < 2 && near(r.tone, 1 / g, 0.03), "contrast \(g) undone")
}

// marks placed a little off, as a finger would: 3 px on 450 px
let sloppy = PalletPose(left: [pose.left[0] + 3, pose.left[1] - 2], right: [pose.right[0] - 2, pose.right[1] + 3])
let sFit = try ColorFit.fit(observed: PalletReader.patches(rgba: img, width: W, height: H, pose: sloppy)!, reference: ref)
check(near(sloppy.mmPerPixel / pose.mmPerPixel, 1, 0.02), "marks 3 px off: scale \(f((sloppy.mmPerPixel / pose.mmPerPixel - 1) * 100)) % off")
check(sFit.median < 1 && sFit.worst < 2, "marks 3 px off: colours still inside the patches")

// a second scan with another white balance, matched to the first
let first = CardReference.fromScan(seen, name: "scan 1")
let cooler = [[0.55, 0.10, 0.02], [0.07, 0.72, 0.05], [0.01, 0.09, 0.88]]
let seen2 = PalletReader.patches(rgba: photo(pose, colours: printed, gain: 0.6, cast: cooler), width: W, height: H, pose: pose)!
let fit2 = try ColorFit.fit(observed: seen2, reference: first)
print("      reference scan: median ΔE00 \(f(fit2.medianBefore)) → \(f(fit2.median)), worst \(f(fit2.worst))")
check(!first.measured && fit2.medianBefore > 5 && fit2.median < 1 && fit2.worst < 2, "two scans matched to each other")

// MARK: 5. What must be refused

func fitError(_ o: [[Double]]) -> ColorFit.FitError? {
    do { _ = try ColorFit.fit(observed: o, reference: ref); return nil } catch { return error as? ColorFit.FitError }
}
let mirrored = PalletReader.patches(rgba: img, width: W, height: H, pose: pose.swapped)
check(mirrored == nil || fitError(mirrored!) == .greysOutOfOrder, "marks swapped: refused")
check(fitError(PalletReader.patches(rgba: photo(pose, colours: printed, gain: 1.6), width: W, height: H, pose: pose)!) == .overexposed, "overexposed white: refused")
check(fitError(seen.map { $0.map { $0 * 0.01 } }) == .tooDark, "too dark: refused")
check(PalletReader.patches(rgba: img, width: W, height: H, pose: PalletPose(left: [20, 1100], right: [470, 1100])) == nil, "card outside the photo: refused")

// MARK: 6. Which photos, and whole-photo correction

func lights(_ elevations: [Double], from first: Int) -> [(index: Int, dir: [Double])] {
    elevations.enumerated().map { i, e in
        let r: Double = e * Double.pi / 180
        return (index: first + i, dir: [cos(r), 0, sin(r)])
    }
}
let rings: [Double] = [2.7, 16, 18.6, 32.6, 44.3, 48.1, 64.6]
let ring = lights(rings, from: 0)
check(PalletReader.framesForColour(ring).highOnly == false, "3 high LEDs: too few, all photos are used")
let twice = ring + lights(rings, from: 7)
check(PalletReader.framesForColour(twice).indices == [4, 5, 6, 11, 12, 13], "only LEDs from 40° up are used for colour")

var planes = [Float](repeating: -1, count: W * H * 3)
let t = Date()
img.withUnsafeBufferPointer { p in
    planes.withUnsafeMutableBufferPointer { ColorCorrector(fit).apply(rgba: p.baseAddress!, width: W, height: H, planes: $0.baseAddress!) }
}
let seconds = Date().timeIntervalSince(t)
var worst = 0.0
for i in stride(from: 0, to: W * H, by: 97) {
    let linear = (0..<3).map { PalletReader.decodeTable[Int(img[i * 4 + $0])] }
    let e = fit.apply(linear).map { ColorMath.encode(max(0, min(1, $0))) }
    for c in 0..<3 { worst = max(worst, (Double(planes[c * W * H + i]) - e[c]).magnitude) }
}
check(worst < 0.5 / 255, "whole photo corrected within \(f(worst * 255, 3)) of 255 (\(f(seconds * 1000, 0)) ms for \(f(Double(W * H) / 1e6, 1)) MP)")

// the corrected photo, read again, has the measured colours
let fixed = (0..<(W * H * 4)).map { i -> UInt8 in i % 4 == 3 ? 255 : UInt8(planes[(i % 4) * W * H + i / 4] * 255 + 0.5) }
let again = PalletReader.patches(rgba: fixed, width: W, height: H, pose: pose)!
let k = ColorMath.luminance(ColorMath.linear(lab: ref.lab[0])) / ColorMath.luminance(again[0])
let left = again.enumerated().map { ColorMath.deltaE00(ColorMath.lab(linear: $1.map { $0 * k }), ref.lab[$0]) }
check(left.max()! < 2, "corrected photo against the measured card: worst ΔE00 \(f(left.max()!))")

let json = try JSONDecoder().decode(PalletCalibration.self, from: JSONEncoder().encode(
    PalletCalibration(left: pose.left, right: pose.right, mmPerPixel: pose.mmPerPixel, observed: seen, photosUsed: 20, fit: fit,
                      reference: ref, takenFrom: nil, date: Date(timeIntervalSince1970: 0))))
check(json.fit == fit && json.pose == pose, "saved and loaded with the project")

print(failures == 0 ? "all passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
