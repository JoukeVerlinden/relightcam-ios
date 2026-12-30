// Calibration pallet from photo files to a finished RTI: reads a synthetic dome capture with the pallet in view,
// builds a corrected RTI and hands the calibration on to a second scan. macOS only (ImageIO, Accelerate).
//   mkdir -p /tmp/pr && cp tools/pallet_rti_test.swift /tmp/pr/main.swift &&
//   swiftc -O RelightCam/Core/*.swift RelightCam/Cloth/*.swift /tmp/pr/main.swift -o /tmp/pr/test && /tmp/pr/test /tmp/pr/out
// The projects it writes to <out>/Projects open in the app (copy them into Documents/Projects of a simulator).
import Foundation
import CoreGraphics

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}
func f(_ v: Double, _ d: Int = 2) -> String { String(format: "%.\(d)f", v) }

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/pallet-rti-test")
try? FileManager.default.removeItem(at: out)
let root = out.appendingPathComponent("Projects")

// the card as printed, and what the camera makes of it: crosstalk, a warm cast and extra contrast
let patches = ["ffffff", "c8c8c8", "777777", "232323", "b03a3a", "d9812f", "e6c32e", "4a9150", "34489a", "1f8aa6", "b85490", "75543f"]
    .map { h -> [Double] in
        let t = (0..<3).map { k in ColorMath.decode(Double(Int(h.dropFirst(k * 2).prefix(2), radix: 16)!) / 255) }
        return zip(t, [0.86, 0.85, 0.79]).map { 0.03 + 0.92 * $0 * $1 }
    }
let card = CardReference(name: "measured card", measured: true, lab: patches.map { ColorMath.lab(linear: $0) })
let camera = [[0.86, 0.10, 0.02], [0.07, 0.72, 0.05], [0.01, 0.09, 0.52]]

let W = 1600, H = 1200
let marks = PalletPose(left: [560, 420], right: [1000, 500])
/// three rings of eight lamps, at 25°, 50° and 75°
let lamps = [25.0, 50, 75].flatMap { el in
    (0..<8).map { k -> [Double] in
        let e = el * Double.pi / 180, a = (Double(k) + el / 50) * Double.pi / 4
        return [cos(e) * cos(a), cos(e) * sin(a), sin(e)]
    }
}

/// Colour of each pixel: linen, with the pallet and its card on top of it when `pallet` is true.
func surface(pallet: Bool) -> [[Double]] {
    let s = marks.markDistancePX / 50
    let ux = (marks.right[0] - marks.left[0]) / marks.markDistancePX, uy = (marks.right[1] - marks.left[1]) / marks.markDistancePX
    let mx = (marks.left[0] + marks.right[0]) / 2, my = (marks.left[1] + marks.right[1]) / 2
    var px: [[Double]] = []
    px.reserveCapacity(W * H)
    for y in 0..<H {
        for x in 0..<W {
            let dx = (Double(x) + 0.5 - mx) / s, dy = (Double(y) + 0.5 - my) / s
            let u = dx * ux + dy * uy, v = dx * uy - dy * ux
            var c = ((x / 6 + y / 6) % 2 == 0) ? [0.42, 0.33, 0.20] : [0.36, 0.28, 0.17]
            if pallet, u.magnitude < 32, v < 4, v > -80 {
                c = [0.02, 0.02, 0.02]
                // checkered marks: two white and two black squares that meet at the measured point
                for m in [-25.0, 25] where (u - m).magnitude < 4 && v.magnitude < 4 && (u - m) * v > 0 { c = [0.8, 0.8, 0.8] }
                for i in 0..<12 {
                    let p = PalletLayout.patchCentreMM(i)
                    if (u - p.x).magnitude <= 6.2 && (v - p.y).magnitude <= 6.2 { c = patches[i] }
                }
            }
            px.append(ColorMath.apply(camera, c))
        }
    }
    return px
}

func scan(_ name: String, pallet: Bool, setup: CaptureSetup) throws -> Project {
    let dir = root.appendingPathComponent(name)
    let p = Project(url: dir, meta: ProjectMeta(name: name, created: Date(), source: "camera"))
    try FileManager.default.createDirectory(at: p.framesDir, withIntermediateDirectories: true)
    let colours = surface(pallet: pallet)
    var tone = [UInt8](repeating: 0, count: 4097)
    for i in 0...4096 { tone[i] = UInt8(ColorMath.encode(pow(Double(i) / 4096, 1.2)) * 255 + 0.5) }
    for (n, l) in lamps.enumerated() {
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for i in 0..<(W * H) {
            for k in 0..<3 { px[i * 4 + k] = tone[Int(min(1, colours[i][k] * 0.9 * l[2]) * 4096)] }
        }
        let file = String(format: "frame_%03d.jpg", n)
        try ImageUtils.write(ImageUtils.makeImage(rgba: px, width: W, height: H)!, to: p.framesDir.appendingPathComponent(file))
        p.meta.frames.append(file)
    }
    p.meta.frameWidth = W
    p.meta.frameHeight = H
    p.meta.setup = setup
    p.meta.leds = Dictionary(uniqueKeysWithValues: p.meta.frames.enumerated().map { ($1, $0) })
    p.applyDomeLights(source: "test") { lamps[$0] }
    return p
}

func build(_ p: Project) throws -> RTIRenderer.Planes {
    let r = try RTIBuilder.build(frames: p.frameURLs, lights: lamps, basis: .hsh, maxSide: 800, output: p.rtiDir,
                                 pixelSizeMM: { p.rtiPixelSizeMM(rtiWidth: $0) }, colour: p.meta.pallet?.fit) { _, _ in }
    p.meta.rti = RTIMeta(basis: .hsh, width: r.width, height: r.height, lightsUsed: r.lightsUsed, date: Date(), seconds: r.seconds,
                         colour: p.meta.pallet?.fit == nil ? nil : p.meta.pallet?.reference?.name)
    p.save()
    return try RTIRenderer.loadPlanes(p.rtiDir)
}

/// ΔE00 of the patches in the RTI, lit from straight above and matched in exposure on the paper white
func differences(_ planes: RTIRenderer.Planes) -> [Double] {
    let w = planes.info.width, h = planes.info.height, s = Double(w) / Double(W)
    let small = PalletPose(left: marks.left.map { $0 * s }, right: marks.right.map { $0 * s })
    let seen = PalletReader.patches(rgba: RTIRenderer.render(planes, lx: 0, ly: 0), width: w, height: h, pose: small)!
    let k = ColorMath.luminance(patches[0]) / ColorMath.luminance(seen[0])
    return seen.enumerated().map { ColorMath.deltaE00(ColorMath.lab(linear: $1.map { $0 * k }), card.lab[$0]) }
}

let setup = CaptureSetup(width: W, height: H, zoom: 1, whiteBalance: [1.9, 1.0, 2.1])
let first = try scan("Pallet scan", pallet: true, setup: setup)
let hs = first.meta.highlights!
let choice = PalletReader.framesForColour(first.usableIndices.map { ($0, hs[$0].dir) })
check(choice.highOnly && choice.indices.count == 16, "the 16 lamps above 40° are used for colour")
let photos = choice.indices.map { first.frameURLs[$0] }

let plain = differences(try build(first))
let r = try PalletReader.read(photos: photos, frameWidth: W, pose: marks, reference: card)
check(r.problem == nil && r.calibration.photosUsed == 16, "photos read: \(r.problem ?? "no problems")")
let fit = r.calibration.fit
check(fit != nil && fit!.median < 1 && fit!.worst < 2, "colour fit: median ΔE00 \(f(fit?.medianBefore ?? -1)) → \(f(fit?.median ?? -1)), worst \(f(fit?.worst ?? -1))")
let turned = try PalletReader.read(photos: photos, frameWidth: W, pose: marks.swapped, reference: card)
check(turned.calibration.pose == marks && turned.calibration.fit == fit, "left and right mark mixed up: corrected")
let noCard = try PalletReader.read(photos: photos, frameWidth: W, pose: PalletPose(left: [100, 1100], right: [540, 1100]), reference: card)
check(noCard.calibration.fit == nil && noCard.problem != nil, "marks in the wrong place: \(noCard.problem ?? "accepted")")

first.meta.pallet = r.calibration
let planes = try build(first)
let corrected = differences(planes)
print("      patches in the RTI: median ΔE00 \(f(ColorFit.median(plain))) → \(f(ColorFit.median(corrected))), worst \(f(plain.max()!)) → \(f(corrected.max()!))")
check(ColorFit.median(plain) > 5 && ColorFit.median(corrected) < 1.5 && corrected.max()! < 3, "the RTI has the corrected colours")
let size = (planes.info.pixelSizeInMM ?? 0) * Double(planes.info.width), real = Double(W) * 50 / marks.markDistancePX
check((size / real - 1).magnitude < 1e-6, "info.json: the RTI is \(f(size, 1)) mm wide")
let saved = Project.load(first.url)
check(saved?.meta.pallet?.fit == fit && saved?.meta.setup == setup, "calibration saved with the project")

let second = try scan("Cloth scan", pallet: false, setup: setup)
check(second.takePallet(from: first) && second.meta.pallet?.fit == fit && second.meta.pallet?.takenFrom == "Pallet scan", "calibration handed to a scan without the pallet")
let linen = RTIRenderer.render(try build(second), lx: 0, ly: 0)
var mean = [0.0, 0.0, 0.0]
for i in 0..<(linen.count / 4) { for k in 0..<3 { mean[k] += ColorMath.decode(Double(linen[i * 4 + k]) / 255) } }
let target = [0.39, 0.305, 0.185]
let scale = ColorMath.luminance(target) / ColorMath.luminance(mean)
let dLinen = ColorMath.deltaE00(ColorMath.lab(linear: mean.map { $0 * scale }), ColorMath.lab(linear: target))
check(dLinen < 1.5, "the linen in that scan has its real colour: ΔE00 \(f(dLinen))")

second.meta.pallet = nil
second.meta.setup?.zoom = 1.3
check(!second.takePallet(from: first) && second.meta.pallet == nil, "other zoom: refused")
second.meta.setup = CaptureSetup(width: W, height: H, zoom: 1, whiteBalance: [1.5, 1.0, 2.6])
check(second.takePallet(from: first) && second.meta.pallet?.fit == nil && second.framePixelSizeMM == first.framePixelSizeMM, "other white balance: scale only")
second.meta.setup = nil
check(!second.takePallet(from: first), "photos from elsewhere: refused")
second.meta.setup = setup
_ = second.takePallet(from: first)

let shared = try Exporter.exportRTI(first)
check(FileManager.default.fileExists(atPath: shared.path), "RTI with calibration.csv exported")
let rows = r.calibration.csv.split(separator: "\n")
check(rows.count == 13 && rows.allSatisfy { $0.split(separator: ",").count == 10 }, "calibration.csv: 12 patches, 10 columns")

print(failures == 0 ? "all passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
