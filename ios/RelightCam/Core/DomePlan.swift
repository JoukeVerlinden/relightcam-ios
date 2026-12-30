import Foundation

/// The dome of 60 LEDs seen from above, as drawn in its assembly booklet: 25 joints, 60 arms, one LED in the
/// middle of every arm. LED 1 is at the top, as in the booklet. In a photo the dome is turned: see `fit`.
enum DomePlan {
    typealias Point = SIMD2<Double>

    /// x to the right, y up, the outer joints at distance 1
    static let joints: [Point] = points([
        0.207, 0.2852, 0.3352, -0.1089, 0, -0.3526, -0.3352, -0.1089, -0.207, 0.2852, 0.6159, 0.2,
        0.3807, -0.5241, -0.3807, -0.5241, -0.6159, 0.2, 0, 0.6474, 0.4144, 0.5704, 0.6704, -0.2178,
        0, -0.7048, -0.6704, -0.2178, -0.4145, 0.5704, 0.3089, 0.9511, 0.8089, 0.5878, 1, 0,
        0.8089, -0.5878, 0.3089, -0.9511, -0.3089, -0.9511, -0.8089, -0.5878, -1, 0, -0.8089, 0.5878,
        -0.3089, 0.9511,
    ])

    /// the two joints of the arm of LED 1, 2, …
    static let arms: [(a: Int, b: Int)] = {
        let n: [Int] = [
            0, 4, 0, 1, 1, 2, 2, 3, 3, 4, 4, 14, 4, 9, 0, 9, 0, 10, 0, 5, 1, 5, 1, 11,
            1, 6, 2, 6, 2, 12, 2, 7, 3, 7, 3, 13, 3, 8, 4, 8, 8, 14, 9, 14, 9, 10, 5, 10,
            5, 11, 6, 11, 6, 12, 7, 12, 7, 13, 8, 13, 8, 23, 14, 23, 14, 24, 9, 24, 9, 15, 10, 15,
            10, 16, 5, 16, 5, 17, 11, 17, 11, 18, 6, 18, 6, 19, 12, 19, 12, 20, 7, 20, 7, 21, 13, 21,
            13, 22, 8, 22, 22, 23, 23, 24, 15, 24, 15, 16, 16, 17, 17, 18, 18, 19, 19, 20, 20, 21, 21, 22,
        ]
        return stride(from: 0, to: n.count, by: 2).map { (n[$0], n[$0 + 1]) }
    }()

    /// the long (A) or the short (B) kind of arm, in the same order
    static let kinds: [Character] = Array("AAAAABAABAABAABAABAABBBBBBBBBBABBAABBAABBAABBAABBAAAAAAAAAAA")

    /// x and y of the light directions in DomeDefault.lp.txt, where LED 1 is at the bottom
    static let directions: [Point] = points([
        0.00000, -0.42926, -0.40825, -0.13265, -0.25231, 0.34727, 0.25231, 0.34727, 0.40825, -0.13265,
        0.42060, -0.57891, 0.15709, -0.64865, -0.15709, -0.64865, -0.42060, -0.57891, -0.56836, -0.34985,
        -0.66545, -0.05104, -0.68055, 0.22112, -0.50836, 0.43243, -0.25418, 0.61711, 0.00000, 0.71557,
        0.25418, 0.61711, 0.50836, 0.43243, 0.68055, 0.22112, 0.66545, -0.05104, 0.56836, -0.34985,
        0.67750, -0.50072, 0.26685, -0.79907, -0.26685, -0.79907, -0.67750, -0.50072, -0.84242, 0.00687,
        -0.68557, 0.48961, -0.25379, 0.80331, 0.25379, 0.80331, 0.68557, 0.48961, 0.84242, 0.00687,
        0.83903, -0.44110, 0.68577, -0.67377, 0.42888, -0.86041, 0.16024, -0.93427, -0.16024, -0.93427,
        -0.42888, -0.86041, -0.68577, -0.67377, -0.83903, -0.44110, -0.93806, -0.13631, -0.95083, 0.14201,
        -0.85271, 0.44400, -0.67879, 0.66166, -0.41951, 0.85003, -0.15877, 0.94817, 0.15877, 0.94817,
        0.41951, 0.85003, 0.67879, 0.66166, 0.85271, 0.44400, 0.95083, 0.14201, 0.93806, -0.13631,
        0.95003, -0.30868, 0.58715, -0.80814, 0.00000, -0.99892, -0.58715, -0.80814, -0.95003, -0.30868,
        -0.95003, 0.30868, -0.58715, 0.80814, 0.00000, 0.99892, 0.58715, 0.80814, 0.95003, 0.30868,
    ])

    /// the same as whole directions: x right, y up, z to the camera
    static let lights: [[Double]] = directions.map { p in
        let up = max(0, 1 - p.x * p.x - p.y * p.y)
        return [p.x, p.y, up.squareRoot()]
    }

    private static func points(_ n: [Double]) -> [Point] {
        stride(from: 0, to: n.count, by: 2).map { Point(n[$0], n[$0 + 1]) }
    }

    /// where LED n (from 0) is in the drawing
    static func led(_ n: Int) -> Point { (joints[arms[n].a] + joints[arms[n].b]) / 2 }

    /// a point turned by quarter turns, against the clock
    static func turned(_ p: Point, _ quarters: Int) -> Point {
        switch ((quarters % 4) + 4) % 4 {
        case 1: return Point(-p.y, p.x)
        case 2: return Point(-p.x, -p.y)
        case 3: return Point(p.y, -p.x)
        default: return p
        }
    }

    struct Fit: Equatable {
        /// quarter turns of the drawing in these photos
        var quarters: Int
        /// the LED (from 0) of every direction, nil where there is none
        var leds: [Int?]
    }

    /// Are these the lights of the dome? nil for any other set of lights.
    static func fit(_ dirs: [[Double]?]) -> Fit? {
        guard dirs.compactMap({ $0 }).count >= 3 else { return nil }
        for q in 0..<4 {
            let at = directions.map { turned($0, q) }
            var leds: [Int?] = []
            for d in dirs {
                guard let d else { leds.append(nil); continue }
                guard d.count == 3, let n = at.firstIndex(where: { abs($0.x - d[0]) < 0.01 && abs($0.y - d[1]) < 0.01 }) else { break }
                leds.append(n)
            }
            if leds.count == dirs.count { return Fit(quarters: q + 2, leds: leds) }
        }
        return nil
    }
}
