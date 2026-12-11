import Foundation
import CoreGraphics

struct Segment: Equatable {
    var a: CGPoint
    var b: CGPoint
    var direction: CGVector {
        let dx = b.x - a.x, dy = b.y - a.y
        let n = max(hypot(dx, dy), 1e-9)
        return CGVector(dx: dx / n, dy: dy / n)
    }
}

/// Acha as duas retas da rampa amarela:
///  - apoio: borda de baixo da região amarela (onde ela encosta no chão);
///  - rampa: borda de cima, descartando trechos paralelos ao apoio.
/// Cada reta é obtida por RANSAC + ajuste por mínimos quadrados (PCA) nos pontos inliers.
enum RampDetector {
    struct Result: Equatable {
        var ramp: Segment
        var base: Segment
        var angleDegrees: Double
    }

    static func detect(mask: Data, width: Int, height: Int, step: Int = 2) -> Result? {
        var top: [CGPoint] = []
        var bottom: [CGPoint] = []
        mask.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            func yellow(_ x: Int, _ y: Int) -> Bool { p[(y * width + x) * 4 + 2] > 127 }
            for x in stride(from: 0, to: width, by: step) {
                var y = 0
                while y < height - step {
                    if yellow(x, y) && yellow(x, y + step) { top.append(CGPoint(x: x, y: y)); break }
                    y += step
                }
                guard y < height - step else { continue }
                var yb = height - 1
                while yb > step {
                    if yellow(x, yb) && yellow(x, yb - step) { bottom.append(CGPoint(x: x, y: yb)); break }
                    yb -= step
                }
            }
        }
        guard top.count >= 20, bottom.count >= 20 else { return nil }

        let threshold = Double(step) * 1.5
        guard let baseInliers = ransac(bottom, threshold: threshold, accept: { _ in true }),
              let base = fit(baseInliers) else { return nil }
        let bd = base.direction
        guard let rampInliers = ransac(top, threshold: threshold, accept: { d in
            let ang = acos(min(1.0, Double(abs(d.dx * bd.dx + d.dy * bd.dy)))) * 180 / .pi
            return ang > 3 && ang < 87
        }), let ramp = fit(rampInliers) else { return nil }

        let rd = ramp.direction
        let angle = acos(min(1.0, Double(abs(rd.dx * bd.dx + rd.dy * bd.dy)))) * 180 / .pi
        return Result(ramp: ramp, base: base, angleDegrees: angle)
    }

    /// RANSAC simples para uma reta. `accept` filtra direções candidatas.
    static func ransac(_ pts: [CGPoint], iterations: Int = 300, threshold: Double,
                       accept: (CGVector) -> Bool) -> [CGPoint]? {
        guard pts.count >= 2 else { return nil }
        var best: [Int] = []
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<iterations {
            let i = Int.random(in: 0..<pts.count, using: &rng)
            let j = Int.random(in: 0..<pts.count, using: &rng)
            guard i != j else { continue }
            let p = pts[i], q = pts[j]
            let dx = q.x - p.x, dy = q.y - p.y
            let n = hypot(dx, dy)
            guard n > 4 else { continue }
            let d = CGVector(dx: dx / n, dy: dy / n)
            guard accept(d) else { continue }
            var inl: [Int] = []
            for (k, r) in pts.enumerated() {
                // distância do ponto à reta
                let dist = abs((r.x - p.x) * d.dy - (r.y - p.y) * d.dx)
                if dist <= threshold { inl.append(k) }
            }
            if inl.count > best.count { best = inl }
        }
        guard best.count >= 15 else { return nil }
        return best.map { pts[$0] }
    }

    /// Ajuste de reta por mínimos quadrados totais (direção principal) e segmento cobrindo os pontos.
    static func fit(_ pts: [CGPoint]) -> Segment? {
        guard pts.count >= 2 else { return nil }
        let n = Double(pts.count)
        let mx = pts.reduce(0) { $0 + $1.x } / n
        let my = pts.reduce(0) { $0 + $1.y } / n
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for p in pts { let dx = p.x - mx, dy = p.y - my; sxx += dx * dx; syy += dy * dy; sxy += dx * dy }
        let theta = 0.5 * atan2(2 * sxy, sxx - syy)
        let d = CGVector(dx: cos(theta), dy: sin(theta))
        var lo = Double.infinity, hi = -Double.infinity
        for p in pts {
            let t = (p.x - mx) * d.dx + (p.y - my) * d.dy
            lo = min(lo, t); hi = max(hi, t)
        }
        return Segment(a: CGPoint(x: mx + lo * d.dx, y: my + lo * d.dy),
                       b: CGPoint(x: mx + hi * d.dx, y: my + hi * d.dy))
    }
}
