// The drawing of the dome must show each LED on the side its light comes from (run from the ios folder):
//   mkdir -p /tmp/dp && cp tools/domeplan_test.swift /tmp/dp/main.swift &&
//   swiftc RelightCam/Core/DomePlan.swift RelightCam/Core/LightPositions.swift /tmp/dp/main.swift -o /tmp/dp/test && /tmp/dp/test
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String) { print((ok ? "ok   " : "FAIL ") + msg); if !ok { failures += 1 } }
func angle(_ x: Double, _ y: Double) -> Double { atan2(y, x) }
func apart(_ a: Double, _ b: Double) -> Double { abs(atan2(sin(a - b), cos(a - b))) * 180 / .pi }

let file = try LightPositions.parse(String(contentsOfFile: "RelightCam/Capture/DomeDefault.lp.txt", encoding: .utf8), name: "dome").directions
let arms = Set(DomePlan.arms.map { [min($0.a, $0.b), max($0.a, $0.b)] })
check(DomePlan.joints.count == 25 && arms.count == 60 && DomePlan.kinds.count == 60, "25 joints and 60 different arms")
check(file.count == 60 && file.indices.allSatisfy { hypot(file[$0][0] - DomePlan.directions[$0].x, file[$0][1] - DomePlan.directions[$0].y) < 1e-3 },
      "the same directions as the light file")
for q in 0..<4 {
    let dirs: [[Double]?] = file.map { d in
        let p = DomePlan.turned(DomePlan.Point(d[0], d[1]), q)
        return [p.x, p.y, d[2]]
    }
    guard let fit = DomePlan.fit(dirs) else { check(false, "turned \(q) times: not recognised"); continue }
    var worst = 0.0
    for (i, d) in dirs.enumerated() {
        let p = DomePlan.turned(DomePlan.led(i), fit.quarters)
        worst = max(worst, apart(angle(d![0], d![1]), angle(p.x, p.y)))
    }
    check(fit.leds == Array(0..<60) && worst < 2, "turned \(q) times: every LED on its own side, at most \(String(format: "%.1f", worst))° off")
}
var some: [[Double]?] = file
some[3] = nil
check(DomePlan.fit(some)?.leds[3] == nil && DomePlan.fit(some)?.leds[4] == 4, "a photo without a direction is left open")
check(DomePlan.fit(file.map { [$0[0] * 0.9, $0[1] * 0.9, $0[2]] }) == nil && DomePlan.fit([]) == nil, "other lights are not the dome")
print(failures == 0 ? "all passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
