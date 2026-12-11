import Foundation
import CoreGraphics

enum MotionClass: String {
    case none = "—"
    case rolling = "Rolamento sem deslizamento"
    case slipping = "Deslizamento (gira de menos)"
    case overspin = "Rotação excessiva (patinando)"

    static func classify(_ ratio: Double?, lower: Double, upper: Double) -> MotionClass {
        guard let ratio, ratio.isFinite else { return .none }
        if ratio < lower { return .slipping }
        if ratio > upper { return .overspin }
        return .rolling
    }
}

struct TrackerConfig {
    var start: CGPoint?
    var end: CGPoint?
    var lengthMeters: Double = 0.5
    var radiusMeters: Double = 0.025
    var window: Int = 9
    var minSpeed: Double = 0.05
    var minPixels: Int = 30
    var lower: Double = 0.9
    var upper: Double = 1.1
    /// Posições (m, a partir do início da pista) onde se mede a velocidade instantânea.
    var pointPositions: [Double] = [0.05, 0.25, 0.45]
    /// Meio intervalo para a velocidade instantânea (s): mede de t − h até t + h.
    var halfWindow: Double = 0.020
    /// Para contar como descida: rolando (v e ω acima do mínimo) por estes frames seguidos…
    var minMovingFrames: Int = 12
    /// …com rotação mínima (rad/s)…
    var minOmega: Double = 1.0
    /// …e percorrendo pelo menos esta distância ao longo da pista (m).
    var minTravel: Double = 0.10

    var scale: Double? { // metros por pixel
        guard let s = start, let e = end else { return nil }
        let px = hypot(e.x - s.x, e.y - s.y)
        return px > 5 ? lengthMeters / px : nil
    }
}

/// Uma linha da tabela de dados de uma descida (um frame).
struct RunRow: Codable {
    var t: Double
    var seq: UInt64
    var x: Double, y: Double
    var s: Double
    var theta: Double
    var thetaValid: Bool = true
    /// Ponto de referência dos gráficos (junção verde/azul na borda da bolinha), em pixels.
    var fx: Double? = nil
    var fy: Double? = nil
    var v: Double?
    var omega: Double?
    var ratio: Double?
}

/// Medida instantânea num ponto da pista.
struct PointMeasurement: Codable {
    var positionM: Double
    var t: Double?      // instante em que o centro da bolinha passou pelo ponto
    var v: Double?      // Δs/Δt em [t − h, t + h]
    var omega: Double?  // Δθ/Δt em [t − h, t + h]
    var ratio: Double?  // ωR/v
}

struct Run: Identifiable, Codable {
    let id: Int
    let date: Date
    var rows: [RunRow]
    var points: [PointMeasurement] = []
    var meanRatio: Double?
    var globalRatio: Double?
    var duration: Double
    var radiusMeters: Double = 0.025
    var halfWindow: Double = 0.020
    /// Ângulo da rampa (graus) no momento da medição.
    var rampAngleDeg: Double?
    // Geometria da pista no momento da medição (para converter pixels em metros depois).
    var originX: Double?
    var originY: Double?
    var dirX: Double?
    var dirY: Double?
    var scale: Double?

    /// ωR/v médio dos pontos medidos (ou média ao longo da descida, se nenhum ponto saiu).
    var summaryRatio: Double? {
        let r = points.compactMap { $0.ratio }
        return r.isEmpty ? meanRatio : r.reduce(0, +) / Double(r.count)
    }

    func point(_ i: Int) -> PointMeasurement? { i < points.count ? points[i] : nil }

    /// Converte pixels em metros, com origem no início da pista.
    /// `alongTrack` = false: x horizontal (para a direita) e y vertical (para cima).
    /// `alongTrack` = true: x ao longo da pista (início → fim) e y perpendicular, para fora da superfície.
    func toMeters(_ px: Double, _ py: Double, alongTrack: Bool) -> (x: Double, y: Double)? {
        guard let ox = originX, let oy = originY, let dx = dirX, let dy = dirY, let sc = scale else { return nil }
        let rx = px - ox, ry = py - oy
        if alongTrack { return ((rx * dx + ry * dy) * sc, (rx * dy - ry * dx) * sc) }
        return (rx * sc, -ry * sc)
    }

    /// Série temporal (t a partir do início da medição) da junção verde/azul ou do centro, em metros.
    func series(marker: Bool, alongTrack: Bool) -> [(t: Double, x: Double, y: Double)] {
        let t0 = rows.first?.t ?? 0
        return rows.compactMap { r in
            let p: (Double, Double)?
            if marker { p = r.fx.flatMap { fx in r.fy.map { (fx, $0) } } } else { p = (r.x, r.y) }
            guard let p, let m = toMeters(p.0, p.1, alongTrack: alongTrack) else { return nil }
            return (r.t - t0, m.x, m.y)
        }
    }

    /// (Re)calcula as medidas instantâneas nos pontos da pista.
    mutating func computePoints(positions: [Double], radius: Double, halfWindow h: Double) {
        radiusMeters = radius
        halfWindow = h
        points = positions.map { Run.instant(rows, at: $0, radius: radius, half: h) }
    }

    static func instant(_ rows: [RunRow], at sP: Double, radius: Double, half h: Double) -> PointMeasurement {
        var m = PointMeasurement(positionM: sP)
        guard rows.count >= 2 else { return m }
        // 1. Instante em que o centro cruza o ponto (interpolação linear entre frames).
        var tP: Double?
        for i in 0..<(rows.count - 1) {
            let a = rows[i], b = rows[i + 1]
            guard a.s != b.s, (a.s - sP) * (b.s - sP) <= 0, b.t - a.t < 0.05 else { continue }
            let f = (sP - a.s) / (b.s - a.s)
            tP = a.t + f * (b.t - a.t)
            break
        }
        guard let tP else { return m }
        m.t = tP
        // 2. Posição e ângulo em t − h e t + h.
        guard let p0 = sample(rows, at: tP - h), let p1 = sample(rows, at: tP + h) else { return m }
        let v = (p1.s - p0.s) / (2 * h)
        m.v = abs(v)
        // A rotação só vale se as duas cores foram vistas em todos os frames do intervalo.
        let rotationSeen = rows.allSatisfy { $0.t <= tP - h || $0.t > tP + h || $0.thetaValid }
        if p0.thetaValid && p1.thetaValid && rotationSeen {
            let om = (p1.theta - p0.theta) / (2 * h)
            m.omega = abs(om)
            if abs(v) > 1e-6 { m.ratio = abs(om) * radius / abs(v) }
        }
        return m
    }

    /// Interpola s e θ no instante t. Exige frames vizinhos próximos (sem buraco > 15 ms).
    static func sample(_ rows: [RunRow], at t: Double) -> (s: Double, theta: Double, thetaValid: Bool)? {
        guard let first = rows.first, let last = rows.last, t >= first.t, t <= last.t else { return nil }
        var lo = 0, hi = rows.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if rows[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = rows[lo], b = rows[hi]
        guard b.t - a.t <= 0.015 else { return nil }
        let f = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        return (a.s + f * (b.s - a.s), a.theta + f * (b.theta - a.theta), a.thetaValid && b.thetaValid)
    }
}

struct TrackerOutput {
    var ballFound = false
    var center: CGPoint?
    var radiusPx: Double?
    var green: CGPoint?
    var blue: CGPoint?
    var thetaDeg: Double?
    /// Ponto da junção verde/azul na borda da bolinha.
    var marker: CGPoint?
    var position: Double?
    var v: Double?
    var omega: Double?
    var ratio: Double?
    var insideTrack = false
    var runActive = false
    var runMeanRatio: Double?
}

/// Rastreamento da bolinha: posição ao longo da pista, ângulo de rotação desembrulhado,
/// v e ω ao vivo (regressão numa janela curta) e, ao fim de cada descida,
/// as medidas instantâneas (±20 ms) nos pontos da pista.
final class MotionTracker {
    var config = TrackerConfig()
    var nextRunID = 1

    private var posWin: [(t: Double, s: Double)] = []
    private var angWin: [(t: Double, a: Double)] = []
    private var lastSeq: UInt64?
    private var lastRawAngle: Double?
    private var unwrapped = 0.0
    private var t0Nanos: Int64?

    /// Últimos frames antes de a descida ser detectada (para medir perto do início).
    private var history: [RunRow] = []
    private var current: Run?
    private var lastValidT = 0.0
    private var movingFrames = 0
    private var ratioSum = 0.0, ratioN = 0
    private var firstValid: (s: Double, a: Double)?
    private var lastValid: (s: Double, a: Double)?
    var onRunFinished: ((Run) -> Void)?

    func reset() {
        posWin.removeAll(); angWin.removeAll(); lastSeq = nil; lastRawAngle = nil
        finishRun()
        history.removeAll()
    }

    func add(_ m: FrameMeasurement) -> TrackerOutput {
        var out = TrackerOutput()
        if t0Nanos == nil { t0Nanos = m.ptsNanos }
        let t = Double(m.ptsNanos - (t0Nanos ?? 0)) / 1e9

        // Buraco grande na sequência → recomeça as janelas.
        if let ls = lastSeq, m.seq > ls + 3 || m.seq <= ls { posWin.removeAll(); angWin.removeAll(); lastRawAngle = nil }
        lastSeq = m.seq

        // Canal 0 = verde, canal 1 = azul; centro = centroide das duas cores.
        let n = m.greenCount + m.blueCount
        guard n >= config.minPixels else {
            posWin.removeAll(); angWin.removeAll(); lastRawAngle = nil; movingFrames = 0
            endRunIfStale(t)
            out.runActive = current != nil
            return out
        }
        let tot = Double(n)
        let cx = (m.green.x * Double(m.greenCount) + m.blue.x * Double(m.blueCount)) / tot
        let cy = (m.green.y * Double(m.greenCount) + m.blue.y * Double(m.blueCount)) / tot
        out.ballFound = true
        out.center = CGPoint(x: cx, y: cy)
        out.radiusPx = sqrt(Double(n) / .pi)

        // Orientação: vetor do centroide azul até o verde.
        var thetaValid = false
        var marker: CGPoint?
        let orientationSeen = m.greenCount >= config.minPixels / 3 && m.blueCount >= config.minPixels / 3
        if orientationSeen {
            out.green = m.green; out.blue = m.blue
            let raw = atan2(m.green.y - m.blue.y, m.green.x - m.blue.x)
            // Ponto de referência dos gráficos: ponta da junção verde/azul na borda da bolinha
            // (perpendicular ao vetor azul→verde, a um raio do centro). Gira junto com a bolinha.
            let rPx = config.scale.map { config.radiusMeters / $0 } ?? sqrt(Double(n) / .pi)
            let jp = CGPoint(x: cx - sin(raw) * rPx, y: cy + cos(raw) * rPx)
            marker = jp
            out.marker = jp
            if let last = lastRawAngle {
                var d = raw - last
                while d > .pi { d -= 2 * .pi }
                while d < -.pi { d += 2 * .pi }
                unwrapped += d
                thetaValid = true
            } else {
                angWin.removeAll()
            }
            lastRawAngle = raw
            out.thetaDeg = raw * 180 / .pi
            angWin.append((t, unwrapped))
        } else {
            lastRawAngle = nil
            angWin.removeAll()
        }

        guard let scale = config.scale, let s0 = config.start, let e0 = config.end else {
            return out
        }
        let L = hypot(e0.x - s0.x, e0.y - s0.y)
        let ux = (e0.x - s0.x) / L, uy = (e0.y - s0.y) / L
        let sPx = (cx - s0.x) * ux + (cy - s0.y) * uy
        let s = sPx * scale
        out.position = s
        out.insideTrack = s >= 0 && s <= config.lengthMeters
        posWin.append((t, s))

        let w = max(3, config.window)
        if posWin.count > w { posWin.removeFirst(posWin.count - w) }
        if angWin.count > w { angWin.removeFirst(angWin.count - w) }

        if posWin.count >= w { out.v = Self.slope(posWin.map { ($0.t, $0.s) }) }
        if angWin.count >= w { out.omega = Self.slope(angWin.map { ($0.t, $0.a) }) }

        if let v = out.v, let om = out.omega, abs(v) >= config.minSpeed, out.insideTrack {
            out.ratio = abs(om) * config.radiusMeters / abs(v)
        }

        let row = RunRow(t: t, seq: m.seq, x: cx, y: cy, s: s, theta: unwrapped, thetaValid: thetaValid,
                         fx: marker.map { Double($0.x) }, fy: marker.map { Double($0.y) },
                         v: out.v, omega: out.omega, ratio: out.ratio)

        // Descida: só começa quando a bolinha está de fato rolando pela pista
        // (v e ω acima do mínimo por vários frames seguidos). Bolinha parada ou
        // apenas identificada não inicia medição. Termina 0,25 s depois do último valor válido.
        let rolling = out.ratio != nil && abs(out.omega ?? 0) >= config.minOmega
        movingFrames = rolling ? movingFrames + 1 : 0
        if out.ratio != nil, current != nil || movingFrames >= config.minMovingFrames {
            if current == nil {
                current = Run(id: nextRunID, date: Date(), rows: history, duration: 0)
                nextRunID += 1
                ratioSum = 0; ratioN = 0; firstValid = nil
            }
            lastValidT = t
            ratioSum += out.ratio!; ratioN += 1
            if firstValid == nil { firstValid = (s, unwrapped) }
            lastValid = (s, unwrapped)
        } else {
            endRunIfStale(t)
        }
        if current != nil {
            current!.rows.append(row)
            out.runActive = true
            out.runMeanRatio = ratioN > 0 ? ratioSum / Double(ratioN) : nil
        }
        history.append(row)
        if let firstKeep = history.firstIndex(where: { t - $0.t <= 0.5 }), firstKeep > 0 { history.removeFirst(firstKeep) }
        return out
    }

    private func endRunIfStale(_ t: Double) {
        if current != nil, t - lastValidT > 0.25 { finishRun() }
    }

    private func finishRun() {
        guard var run = current else { return }
        current = nil
        // Só vale como medição se a bolinha rolou de verdade: andou uma distância mínima
        // pela pista e girou pelo menos 1 rad. Senão é descartada.
        guard ratioN >= config.minMovingFrames, let f = firstValid, let l = lastValid,
              abs(l.s - f.s) >= config.minTravel, abs(l.a - f.a) >= 1.0 else { return }
        run.meanRatio = ratioSum / Double(ratioN)
        if let f = firstValid, let l = lastValid, abs(l.s - f.s) > 1e-4 {
            run.globalRatio = abs(l.a - f.a) * config.radiusMeters / abs(l.s - f.s)
        }
        run.duration = (run.rows.last?.t ?? 0) - (run.rows.first?.t ?? 0)
        if let s = config.start, let e = config.end, let sc = config.scale {
            let L = max(hypot(e.x - s.x, e.y - s.y), 1e-9)
            run.originX = s.x; run.originY = s.y
            run.dirX = (e.x - s.x) / L; run.dirY = (e.y - s.y) / L
            run.scale = sc
        }
        run.computePoints(positions: config.pointPositions, radius: config.radiusMeters, halfWindow: config.halfWindow)
        onRunFinished?(run)
    }

    /// Inclinação da reta de mínimos quadrados (derivada suavizada).
    static func slope(_ pts: [(Double, Double)]) -> Double? {
        let n = Double(pts.count)
        guard n >= 2 else { return nil }
        let mt = pts.reduce(0) { $0 + $1.0 } / n
        let my = pts.reduce(0) { $0 + $1.1 } / n
        var num = 0.0, den = 0.0
        for (t, y) in pts { num += (t - mt) * (y - my); den += (t - mt) * (t - mt) }
        return den > 0 ? num / den : nil
    }
}
