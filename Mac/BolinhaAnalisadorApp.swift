import SwiftUI
import AppKit
import Charts

@main
struct BolinhaAnalisadorApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Bolinha Analisador") {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.live)
                .frame(minWidth: 1100, minHeight: 760)
        }
    }
}

enum MainTab: String { case measure, angles }

struct ContentView: View {
    @AppStorage("BolinhaAbaPrincipal") private var tab: MainTab = .measure

    var body: some View {
        TabView(selection: $tab) {
            MainLayout()
                .tabItem { Text("Medições") }
                .tag(MainTab.measure)
            AngleTableView()
                .tabItem { Text("Tabela por ângulo") }
                .tag(MainTab.angles)
        }
        .padding(.top, 4)
    }
}

/// Vídeo + lista de medições à esquerda, barra lateral à direita.
struct MainLayout: View {
    @EnvironmentObject var model: AppModel
    @State private var selection = Set<Int>()

    /// Medição mostrada nos gráficos: a selecionada, ou a mais recente.
    private var chartRun: Run? {
        if selection.count == 1, let id = selection.first, let r = model.runs.first(where: { $0.id == id }) { return r }
        return model.runs.last
    }

    var body: some View {
        HSplitView {
            VSplitView {
                VStack(spacing: 0) {
                    HStack {
                        Picker("", selection: $model.viewMode) {
                            ForEach(ViewMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 340)
                        Spacer()
                        Text(model.mode.hint)
                            .foregroundStyle(model.mode == .none ? Color.secondary : Color.orange)
                            .font(.callout.bold())
                        if model.mode != .none { Button("Cancelar") { model.mode = .none } }
                    }
                    .padding(8)
                    VideoArea()
                }
                .frame(minHeight: 280)
                RunsTable(selection: $selection)
                    .frame(minHeight: 150, idealHeight: 260)
            }
            .frame(minWidth: 640)

            SidebarView(chartRun: chartRun)
                .frame(minWidth: 360, idealWidth: 400, maxWidth: 560)
        }
    }
}

// MARK: - Vídeo + sobreposições

struct VideoArea: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if model.viewMode != .masks {
                    PixelBufferView(model: model)
                }
                if model.viewMode != .video, let img = live.maskImage {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .aspectRatio(contentMode: .fit)
                        .opacity(model.viewMode == .masks ? 1 : 0.6)
                }
                OverlayView(size: geo.size)
                if live.connection != .connected {
                    Text(live.connection == .noDevice
                         ? "Conecte o iPhone pelo cabo USB"
                         : "iPhone conectado. Abra o app Bolinha Câmera.")
                        .font(.title2.bold()).foregroundStyle(.white)
                        .padding().background(.black.opacity(0.6)).cornerRadius(10)
                } else if live.receivedFPS == 0 {
                    Text("iPhone conectado, mas sem vídeo.\nDeixe o app Bolinha Câmera aberto na tela e com \"Transmitir\" ligado.")
                        .multilineTextAlignment(.center)
                        .font(.title3.bold()).foregroundStyle(.white)
                        .padding().background(.orange.opacity(0.8)).cornerRadius(10)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { p in model.handleClick(at: p, viewSize: geo.size) }
        }
    }
}

struct OverlayView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState
    let size: CGSize

    var body: some View {
        Canvas { ctx, sz in
            let r = AppModel.fitRect(image: live.imageSize, in: sz)
            guard r.width > 0 else { return }
            let k = r.width / live.imageSize.width
            func v(_ p: CGPoint) -> CGPoint { CGPoint(x: r.minX + p.x * k, y: r.minY + p.y * k) }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ w: CGFloat = 2, dash: [CGFloat] = []) {
                var path = Path(); path.move(to: v(a)); path.addLine(to: v(b))
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: w, dash: dash))
            }
            func dot(_ p: CGPoint, _ rad: CGFloat, _ color: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x: v(p).x - rad, y: v(p).y - rad, width: 2 * rad, height: 2 * rad)), with: .color(color))
            }
            // Rampa e apoio
            if let ramp = live.ramp {
                line(ramp.ramp.a, ramp.ramp.b, .orange, 3)
                line(ramp.base.a, ramp.base.b, .pink, 3)
            }
            // Pista marcada
            if let s = model.config.trackStart {
                dot(s, 6, .cyan)
                ctx.draw(Text("início").font(.caption.bold()).foregroundColor(.cyan), at: CGPoint(x: v(s).x, y: v(s).y - 14))
            }
            if let e = model.config.trackEnd {
                dot(e, 6, .red)
                ctx.draw(Text("fim").font(.caption.bold()).foregroundColor(.red), at: CGPoint(x: v(e).x, y: v(e).y - 14))
            }
            if let s = model.config.trackStart, let e = model.config.trackEnd {
                line(s, e, .white.opacity(0.8), 1.5, dash: [6, 4])
                // Pontos de medição da velocidade instantânea
                let L = max(model.config.trackLengthCm, 0.1)
                for (i, cm) in model.config.pointsCm.enumerated() {
                    let f = cm / L
                    let p = CGPoint(x: s.x + (e.x - s.x) * f, y: s.y + (e.y - s.y) * f)
                    let q = v(p)
                    var d = Path()
                    d.move(to: CGPoint(x: q.x, y: q.y - 7)); d.addLine(to: CGPoint(x: q.x + 7, y: q.y))
                    d.addLine(to: CGPoint(x: q.x, y: q.y + 7)); d.addLine(to: CGPoint(x: q.x - 7, y: q.y)); d.closeSubpath()
                    ctx.fill(d, with: .color(.yellow))
                    ctx.stroke(d, with: .color(.black), lineWidth: 1)
                    ctx.draw(Text("P\(i + 1)").font(.caption.bold()).foregroundColor(.yellow), at: CGPoint(x: q.x, y: q.y + 16))
                }
            }
            let o = live.output
            // Rastro do ponto de referência (junção verde/azul)
            if live.trail.count > 1 {
                var path = Path()
                path.move(to: v(live.trail[0]))
                for p in live.trail.dropFirst() { path.addLine(to: v(p)) }
                ctx.stroke(path, with: .color(.cyan.opacity(0.85)), lineWidth: 2)
            }
            if let c = o.center {
                let rad = (o.radiusPx ?? 10) * k
                ctx.stroke(Path(ellipseIn: CGRect(x: v(c).x - rad, y: v(c).y - rad, width: 2 * rad, height: 2 * rad)),
                           with: .color(.white), lineWidth: 1.5)
                dot(c, 4, .white)
                if let g = o.green, let b = o.blue {
                    // Linha divisória verde/azul: perpendicular ao vetor azul→verde, passando pelo centro.
                    let dx = g.x - b.x, dy = g.y - b.y, n = max(hypot(dx, dy), 1e-6)
                    let px = -dy / n, py = dx / n
                    let R = o.radiusPx ?? 10
                    line(CGPoint(x: c.x - px * R, y: c.y - py * R), CGPoint(x: c.x + px * R, y: c.y + py * R), .white, 2)
                    dot(g, 3, .green)
                    dot(b, 3, .blue)
                }
                if let mk = o.marker { dot(mk, 5, .cyan) }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Mostra o último frame decodificado direto do IOSurface (muito barato).
struct PixelBufferView: NSViewRepresentable {
    let model: AppModel

    final class LayerView: NSView {
        weak var model: AppModel?
        var timer: Timer?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspect
            layer?.backgroundColor = NSColor.black.cgColor
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { timer?.invalidate() }
        private var last: CVPixelBuffer?
        func tick() {
            guard let pb = model?.currentPixelBuffer(), pb !== last else { return }
            last = pb
            if let surf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                layer?.contents = surf
                CATransaction.commit()
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> LayerView {
        let v = LayerView(frame: .zero)
        v.model = model
        return v
    }
    func updateNSView(_ nsView: LayerView, context: Context) {}
}

// MARK: - Barra lateral

enum SidebarPanel: String, CaseIterable, Identifiable {
    case results = "Resultados ao vivo"
    case chart = "Gráfico"
    var id: String { rawValue }
}

struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    let chartRun: Run?
    @State private var panel: SidebarPanel = .results

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Picker("", selection: $panel) {
                    ForEach(SidebarPanel.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch panel {
                case .results: ResultsBox()
                case .chart: GroupBox { MotionChartsView(run: chartRun) }
                }
                ConnectionBox()
                AngleSourceBox()
                TrackBox()
                ColorsBox()
                ClassificationBox()
                if let err = model.errorText { Text(err).foregroundStyle(.red) }
            }
            .padding(12)
        }
    }
}

func fmt(_ v: Double?, _ f: String = "%.3f") -> String { v.map { String(format: f, $0) } ?? "—" }

func classColor(_ c: MotionClass) -> Color {
    switch c {
    case .rolling: return .green
    case .slipping: return .red
    case .overspin: return .orange
    case .none: return .gray
    }
}

struct ResultsBox: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState

    var body: some View {
        GroupBox("Resultados ao vivo") {
            VStack(alignment: .leading, spacing: 6) {
                let cls = model.classify(live.output.ratio)
                Text(cls.rawValue)
                    .font(.title3.bold()).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(10)
                    .background(classColor(cls)).cornerRadius(8)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    row("Ângulo da rampa", fmt(live.rampAngle, "%.2f°"))
                    row("Ângulo da pista marcada", fmt(live.trackAngle, "%.2f°"))
                    row("v (translação)", fmt(live.output.v.map(abs), "%.3f m/s"))
                    row("ω (rotação)", live.output.omega.map { String(format: "%.2f rad/s  (%.0f rpm)", abs($0), abs($0) * 60 / (2 * .pi)) } ?? "—")
                    row("ωR/v instantâneo", fmt(live.output.ratio))
                    row("ωR/v média (descida atual)", fmt(live.output.runMeanRatio))
                    row("Posição na pista", fmt(live.output.position.map { $0 * 100 }, "%.1f cm"))
                    row("Bolinha", live.output.ballFound ? (live.output.insideTrack ? "na pista" : "fora da pista") : "não encontrada")
                }
                .font(.body.monospacedDigit())
                Text("Valores ao vivo (janela curta). As medições nos pontos P1, P2 e P3 aparecem na lista abaixo do vídeo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v) }
    }
}

struct ConnectionBox: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState
    var body: some View {
        GroupBox("Conexão USB") {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Circle().fill(live.connection == .connected ? .green : (live.connection == .waitingForApp ? .orange : .red))
                        .frame(width: 10, height: 10)
                    Text(live.connection == .connected ? "Conectado" :
                            live.connection == .waitingForApp ? "iPhone no cabo, app fechado" : "Sem iPhone no cabo")
                }
                if !live.deviceInfo.isEmpty { Text(live.deviceInfo).font(.caption).foregroundStyle(.secondary) }
                Text(String(format: "Recebido: %.0f fps · câmera: %.1f fps", live.receivedFPS, live.captureFPS))
                HStack {
                    Text("Frames perdidos: \(live.lostFrames)")
                        .foregroundStyle(live.lostFrames > 0 ? .red : .primary).bold()
                    Spacer()
                    Button("Zerar") { model.resetCounters() }.controlSize(.small)
                }
                Text("Descartados aguardando keyframe: \(live.skippedFrames) · fila: \(live.backlog)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout.monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TrackBox: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GroupBox("Pista e bolinha") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button("Marcar início e fim") { model.mode = .markStart }
                    if model.config.trackStart != nil {
                        Button("Apagar") { model.config.trackStart = nil; model.config.trackEnd = nil }
                    }
                }
                HStack {
                    Text("Comprimento real:")
                    TextField("", value: $model.config.trackLengthCm, format: .number).frame(width: 70)
                    Text("cm")
                }
                HStack {
                    Text("Raio da bolinha:")
                    TextField("", value: $model.config.ballRadiusMm, format: .number).frame(width: 70)
                    Text("mm")
                }
                if let s = model.config.trackStart, let e = model.config.trackEnd {
                    let px = hypot(e.x - s.x, e.y - s.y)
                    let mmPerPx = model.config.trackLengthCm * 10 / max(px, 1)
                    Text(String(format: "L = %.0f px · escala = %.3f mm/px", px, mmPerPx))
                        .font(.caption).foregroundStyle(.secondary)
                    LiveSizeText(mmPerPx: mmPerPx)
                } else {
                    Text("Marque a pista para calcular v, ω e ωR/v.").font(.caption).foregroundStyle(.orange)
                }
                Divider()
                Text("Pontos da velocidade instantânea (cm a partir do início)").font(.callout.bold())
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("P\(i + 1) · \(AppConfig.pointNames[i])").font(.caption)
                            TextField("", value: $model.config.pointsCm[i], format: .number).frame(width: 60)
                        }
                    }
                    Button("Padrão") {
                        model.config.pointsCm = AppConfig.defaultPoints(lengthCm: model.config.trackLengthCm)
                    }
                    .help("10 %, 50 % e 90 % do comprimento da pista")
                }
                HStack {
                    Text("Intervalo: ±")
                    TextField("", value: $model.config.instantHalfWindowMs, format: .number).frame(width: 50)
                    Text(String(format: "ms  (Δt = %.0f ms)", 2 * model.config.instantHalfWindowMs))
                }
                Text("v = Δs/Δt entre t − \(Int(model.config.instantHalfWindowMs)) ms e t + \(Int(model.config.instantHalfWindowMs)) ms, onde t é o instante em que o centro da bolinha passa pelo ponto.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("Procurar a bolinha só perto da pista", isOn: $model.config.restrictToTrack)
                HStack {
                    Text("Janela de suavização:")
                    Stepper("\(model.config.window) frames", value: $model.config.window, in: 3...61, step: 2)
                }
                HStack {
                    Text("v mínima:")
                    TextField("", value: $model.config.minSpeed, format: .number).frame(width: 60)
                    Text("m/s")
                }
                HStack {
                    Text("Contar descida só se rolar ao menos")
                    TextField("", value: $model.config.minTravelCm, format: .number).frame(width: 50)
                    Text("cm")
                }
                Text("A medição começa quando a bolinha rola (v e ω acima do mínimo por 50 ms seguidos). Parado não gera medição.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Tamanho medido na imagem (ao vivo), isolado para não redesenhar os campos da pista.
struct LiveSizeText: View {
    @EnvironmentObject var live: LiveState
    let mmPerPx: Double

    var body: some View {
        if let rpx = live.output.radiusPx {
            Text(String(format: "Raio medido na imagem ≈ %.1f mm", rpx * mmPerPx))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ColorsBox: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GroupBox("Cores") {
            VStack(alignment: .leading, spacing: 8) {
                colorRow("Verde", .green, show: $model.showGreenMask)
                colorRow("Azul", .blue, show: $model.showBlueMask)
                colorRow("Amarelo", .yellow, show: $model.showYellowMask)
                Text("Clique no botão da cor e depois na imagem. Use \"Vídeo + máscaras\" para conferir.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func colorRow(_ name: String, _ slot: ColorSlot, show: Binding<Bool>) -> some View {
        let c = $model.config[dynamicMember: slot.keyPath]
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                RoundedRectangle(cornerRadius: 4).fill(c.wrappedValue.color).frame(width: 28, height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary))
                Button(name) { model.mode = .pick(slot) }
                    .buttonStyle(.borderedProminent)
                    .tint(model.mode == .pick(slot) ? .orange : .accentColor)
                Spacer()
                Toggle("máscara", isOn: show)
                    .onChange(of: show.wrappedValue) { model.maskTogglesChanged() }
                    .controlSize(.small)
            }
            HStack {
                Text("Tolerância").font(.caption)
                Slider(value: c.tolerance, in: 0...100)
                Text("\(Int(c.wrappedValue.tolerance))").font(.caption.monospacedDigit()).frame(width: 26)
            }
            let hsv = c.wrappedValue.hsv
            Text(String(format: "H %.0f°  S %.2f  V %.2f", hsv.h, hsv.s, hsv.v)).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct ClassificationBox: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        GroupBox("Limites da classificação") {
            HStack {
                Text("Sem deslizamento entre")
                TextField("", value: $model.config.lowerLimit, format: .number).frame(width: 50)
                Text("e")
                TextField("", value: $model.config.upperLimit, format: .number).frame(width: 50)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Lista de medições

struct RunsTable: View {
    @EnvironmentObject var model: AppModel
    @Binding var selection: Set<Int>

    private var rows: [Run] { Array(model.runs.reversed()) } // mais recente em cima

    private func pointHeader(_ i: Int, _ what: String) -> String {
        let cm = i < model.config.pointsCm.count ? model.config.pointsCm[i] : 0
        return "\(what) P\(i + 1) (\(String(format: "%g", cm)) cm)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Medições (\(rows.count))").font(.headline)
                Text("v e ω instantâneos: Δt = \(String(format: "%g", 2 * model.config.instantHalfWindowMs)) ms em volta de cada ponto")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Alterar ângulo…") { model.askAngle(for: selection) }
                    .disabled(selection.isEmpty)
                    .help("Corrige o ângulo das medições selecionadas (muda a linha delas na tabela por ângulo)")
                Button("Apagar selecionadas") { model.deleteRuns(selection); selection.removeAll() }
                    .disabled(selection.isEmpty)
                Button("Limpar lista") { model.clearRuns(); selection.removeAll() }
                    .disabled(rows.isEmpty)
                Menu("Exportar CSV") {
                    Button("Resumo das medições (uma linha por descida)…") { model.exportSummaryCSV() }
                    Button("Dados completos (todos os frames)…") { model.exportFullCSV() }
                }
                .fixedSize()
                .disabled(rows.isEmpty)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)

            Table(rows, selection: $selection) {
                Group {
                    TableColumn("#") { (r: Run) in Text("\(r.id)").monospacedDigit() }.width(32)
                    TableColumn("Ângulo da rampa") { (r: Run) in Text(fmt(r.rampAngleDeg, "%.2f°")).monospacedDigit() }.width(min: 70, ideal: 96)
                    TableColumn(pointHeader(0, "v")) { (r: Run) in Text(fmt(r.point(0)?.v, "%.3f m/s")).monospacedDigit() }
                    TableColumn(pointHeader(1, "v")) { (r: Run) in Text(fmt(r.point(1)?.v, "%.3f m/s")).monospacedDigit() }
                    TableColumn(pointHeader(2, "v")) { (r: Run) in Text(fmt(r.point(2)?.v, "%.3f m/s")).monospacedDigit() }
                }
                Group {
                    TableColumn(pointHeader(0, "ω")) { (r: Run) in Text(fmt(r.point(0)?.omega, "%.1f rad/s")).monospacedDigit() }
                    TableColumn(pointHeader(1, "ω")) { (r: Run) in Text(fmt(r.point(1)?.omega, "%.1f rad/s")).monospacedDigit() }
                    TableColumn(pointHeader(2, "ω")) { (r: Run) in Text(fmt(r.point(2)?.omega, "%.1f rad/s")).monospacedDigit() }
                }
                Group {
                    TableColumn("ωR/v P1") { (r: Run) in ratioText(r.point(0)?.ratio) }.width(min: 56, ideal: 64)
                    TableColumn("ωR/v P2") { (r: Run) in ratioText(r.point(1)?.ratio) }.width(min: 56, ideal: 64)
                    TableColumn("ωR/v P3") { (r: Run) in ratioText(r.point(2)?.ratio) }.width(min: 56, ideal: 64)
                    TableColumn("ωR/v médio") { (r: Run) in ratioText(r.summaryRatio).bold() }.width(min: 64, ideal: 76)
                    TableColumn("Classificação") { (r: Run) in
                        let c = model.classify(r.summaryRatio)
                        Text(c.rawValue).foregroundStyle(classColor(c)).bold()
                    }
                    .width(min: 120, ideal: 200)
                }
            }
            .overlay {
                if rows.isEmpty {
                    Text("Nenhuma medição ainda. Solte a bolinha na rampa: cada descida entra nesta lista.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func ratioText(_ v: Double?) -> Text {
        let t = Text(fmt(v, "%.3f")).monospacedDigit()
        return v == nil ? t : t.foregroundColor(classColor(model.classify(v)))
    }
}

// MARK: - Gráficos (junção verde/azul)

struct ChartPoint: Identifiable {
    let id: Int
    let series: String
    let a: Double
    let b: Double
}

struct MotionChartsView: View {
    @EnvironmentObject var model: AppModel
    let run: Run?

    private let markerName = "Junção verde/azul"
    private let centerName = "Centro da bolinha"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(run.map { "Ponto \(markerName.lowercased()) – medição #\($0.id)" } ?? "Ponto \(markerName.lowercased())")
                .font(.headline)
            Text("Mostra a medição selecionada na lista, ou a mais recente.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Eixos", selection: $model.config.chartAlongTrack) {
                Text("Horizontal / vertical").tag(false)
                Text("Pista / perpendicular").tag(true)
            }
            .pickerStyle(.segmented)
            Toggle("Mostrar \(centerName.lowercased())", isOn: $model.config.chartShowCenter)
            if let run {
                let along = model.config.chartAlongTrack
                let mk = run.series(marker: true, alongTrack: along)
                let center = model.config.chartShowCenter ? run.series(marker: false, alongTrack: along) : []
                if mk.isEmpty {
                    Text("Esta medição não tem posições da junção verde/azul (medições antigas não guardavam esse ponto).").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    let xName = along ? "Ao longo da pista (cm)" : "x horizontal (cm)"
                    let yName = along ? "Perpendicular à pista (cm)" : "y vertical (cm)"
                    VStack(spacing: 14) {
                        timeChart(title: "\(yName) × tempo", yLabel: yName, mk: mk.map { ($0.t, $0.y * 100) },
                                  center: center.map { ($0.t, $0.y * 100) })
                            .frame(height: 200)
                        pathChart(mk: mk.map { ($0.x * 100, $0.y * 100) }, center: center.map { ($0.x * 100, $0.y * 100) },
                                  xLabel: xName, yLabel: yName)
                    }
                    Text("Ponto de referência: ponta da junção verde/azul na borda da bolinha. Origem no início da pista; tempo a partir do início da medição.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Faça uma descida da bolinha (ou selecione uma medição na lista) para ver os gráficos.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(8)
    }

    private func points(_ mk: [(Double, Double)], _ center: [(Double, Double)]) -> [ChartPoint] {
        var out: [ChartPoint] = []
        for (i, p) in mk.enumerated() { out.append(ChartPoint(id: i, series: markerName, a: p.0, b: p.1)) }
        let off = mk.count
        for (i, p) in center.enumerated() { out.append(ChartPoint(id: off + i, series: centerName, a: p.0, b: p.1)) }
        return out
    }

    private func timeChart(title: String, yLabel: String, mk: [(Double, Double)], center: [(Double, Double)]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.bold())
            Chart(points(mk, center)) { p in
                LineMark(x: .value("t (s)", p.a), y: .value(yLabel, p.b), series: .value("Série", p.series))
                    .foregroundStyle(by: .value("Série", p.series))
                    .lineStyle(StrokeStyle(lineWidth: p.series == markerName ? 2 : 1.5,
                                           dash: p.series == markerName ? [] : [5, 3]))
            }
            .chartForegroundStyleScale([markerName: Color.cyan, centerName: Color.red])
            .chartXAxisLabel("t (s)")
            .chartYAxisLabel(yLabel)
            .chartLegend(.hidden)
        }
    }

    private func pathChart(mk: [(Double, Double)], center: [(Double, Double)], xLabel: String, yLabel: String) -> some View {
        // Mesma escala nos dois eixos para a trajetória não ficar deformada.
        let all = mk + center
        let xs = all.map(\.0), ys = all.map(\.1)
        let span = max((xs.max() ?? 1) - (xs.min() ?? 0), (ys.max() ?? 1) - (ys.min() ?? 0), 1) * 1.05
        let cx = ((xs.max() ?? 0) + (xs.min() ?? 0)) / 2, cy = ((ys.max() ?? 0) + (ys.min() ?? 0)) / 2
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Trajetória (y × x)").font(.caption.bold())
                Spacer()
                Circle().fill(.cyan).frame(width: 8, height: 8); Text(markerName).font(.caption2)
                if !center.isEmpty { Circle().fill(.red).frame(width: 8, height: 8); Text(centerName).font(.caption2) }
            }
            Chart(points(mk, center)) { p in
                LineMark(x: .value(xLabel, p.a), y: .value(yLabel, p.b), series: .value("Série", p.series))
                    .foregroundStyle(by: .value("Série", p.series))
            }
            .chartForegroundStyleScale([markerName: Color.cyan, centerName: Color.red])
            .chartXScale(domain: (cx - span / 2)...(cx + span / 2))
            .chartYScale(domain: (cy - span / 2)...(cy + span / 2))
            .chartXAxisLabel(xLabel)
            .chartYAxisLabel(yLabel)
            .chartLegend(.hidden)
            .aspectRatio(1, contentMode: .fit)
        }
    }
}
