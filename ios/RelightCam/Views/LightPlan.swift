import SwiftUI

/// The lights seen from above (x right, y up). The dome of 60 LEDs is drawn as in its assembly booklet, with its
/// arms and joints; any other set of lights is a circle with rings at 30° and 60° above the cloth.
struct LightPlan: View, Equatable {
    /// light directions, nil where there is none
    let directions: [[Double]?]
    /// lights that are not used
    var grey: Set<Int> = []
    /// the light that is on
    var highlight: Int?

    /// where everything goes in a square of the given side
    struct Layout {
        let fit: DomePlan.Fit?
        let lights: [CGPoint?]
        let joints: [CGPoint]
        let centre: CGPoint
        let radius: CGFloat

        init(_ directions: [[Double]?], in size: CGSize) {
            let side = min(size.width, size.height), c = CGPoint(x: size.width / 2, y: size.height / 2), r = side * 0.46
            func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: c.x + CGFloat(x) * r, y: c.y - CGFloat(y) * r) }
            func at(_ p: DomePlan.Point) -> CGPoint { at(p.x, p.y) }
            let f = DomePlan.fit(directions)
            var points: [CGPoint?] = []
            for (i, d) in directions.enumerated() {
                if let f, let led = f.leds[i] {
                    points.append(at(DomePlan.turned(DomePlan.led(led), f.quarters)))
                } else if let d, d.count == 3 {
                    points.append(at(d[0], d[1]))
                } else {
                    points.append(nil)
                }
            }
            fit = f
            lights = points
            joints = f.map { f in DomePlan.joints.map { at(DomePlan.turned($0, f.quarters)) } } ?? []
            centre = c
            radius = r
        }

        /// the light nearest to a point
        func nearest(to p: CGPoint) -> Int? {
            var best: Int?, near = CGFloat.infinity
            for (i, q) in lights.enumerated() {
                guard let q else { continue }
                let d = hypot(q.x - p.x, q.y - p.y)
                if d < near { near = d; best = i }
            }
            return best
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let plan = Layout(directions, in: size), side = min(size.width, size.height), tiny = side < 70
            func disc(_ p: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }

            if plan.fit != nil {
                for (i, arm) in DomePlan.arms.enumerated() {
                    var line = Path()
                    line.move(to: plan.joints[arm.a])
                    line.addLine(to: plan.joints[arm.b])
                    ctx.stroke(line, with: .color(DomePlan.kinds[i] == "A" ? Look.armA : Look.armB),
                               style: StrokeStyle(lineWidth: side * (tiny ? 0.017 : 0.011), lineCap: .round))
                }
                if !tiny {
                    for p in plan.joints {
                        ctx.fill(disc(p, side * 0.009), with: .color(Look.panel))
                        ctx.stroke(disc(p, side * 0.009), with: .color(Look.strong), lineWidth: max(0.6, side * 0.003))
                    }
                }
            } else {
                ctx.fill(disc(plan.centre, plan.radius * 1.06), with: .color(Look.pale))
                ctx.stroke(disc(plan.centre, plan.radius * 1.06), with: .color(Look.strong), lineWidth: 1)
                if !tiny {
                    for f in [cos(Double.pi / 6), cos(Double.pi / 3)] {
                        ctx.stroke(disc(plan.centre, plan.radius * CGFloat(f)), with: .color(Look.strong), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    }
                }
            }

            for (i, p) in plan.lights.enumerated() {
                guard let p, i != highlight else { continue }
                let off = grey.contains(i)
                if tiny {
                    ctx.fill(disc(p, side * 0.022), with: .color(off ? Look.strong : Look.blue))
                } else {
                    let r = side * 0.02
                    ctx.fill(disc(p, r), with: .color(Look.panel))
                    ctx.stroke(disc(p, r), with: .color(off ? Look.strong : Look.blue), style: StrokeStyle(lineWidth: max(1, side * 0.005), dash: off ? [2, 1.5] : []))
                }
            }
            if let on = highlight, plan.lights.indices.contains(on), let p = plan.lights[on] {
                LightPlan.drawLit(ctx, at: p, number: (plan.fit?.leds[on] ?? on) + 1, side: side)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("\(directions.compactMap { $0 }.count) light positions seen from above")
    }

    /// the LED that is on: filled blue, with its number
    static func drawLit(_ ctx: GraphicsContext, at p: CGPoint, number: Int, side: CGFloat) {
        let r = max(7, side * 0.046)
        let disc = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        ctx.fill(disc, with: .color(Look.blue))
        ctx.stroke(disc, with: .color(Look.panel), lineWidth: 1.5)
        ctx.draw(Text(verbatim: "\(number)").font(.custom(Font.Inter.semibold.rawValue, fixedSize: r)).foregroundStyle(.white), at: p)
    }
}

extension Project {
    /// the light of each photo, nil where none was found
    var lightDirections: [[Double]?] { (meta.highlights ?? []).map { $0.valid ? $0.dir : nil } }

    /// "LED 13" in a dome scan, otherwise the number of the photo
    func photoLabel(_ i: Int) -> String {
        if meta.lightsFrom != nil, let led = meta.leds?[meta.frames[i]] { return "LED \(led + 1)" }
        return "\(i + 1)"
    }
}
