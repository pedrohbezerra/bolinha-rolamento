import SwiftUI
import Charts

/// Ângulo que será gravado na próxima medição (detectado ou informado à mão).
struct AngleSourceBox: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GroupBox("Ângulo gravado nas medições") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: $model.config.manualAngleEnabled) {
                    Text("Detectado na rampa").tag(false)
                    Text("Informado à mão").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if model.config.manualAngleEnabled {
                    HStack {
                        Text("Ângulo:")
                        TextField("", value: $model.config.manualAngleDeg, format: .number).frame(width: 60)
                        Stepper("°", value: $model.config.manualAngleDeg, in: 1...90, step: 1)
                    }
                }
                NextAngleText()
                Text("Cada descida é guardada na linha do grau correspondente na aba \"Tabela por ângulo\".")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Mostra em que linha da tabela a próxima medição vai entrar (atualiza ao vivo).
struct NextAngleText: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState

    var body: some View {
        let a = model.config.manualAngleEnabled ? model.config.manualAngleDeg : (live.rampAngle ?? live.trackAngle)
        if let a {
            Text(String(format: "Próxima medição: %.1f° → linha %d°", a, min(90, max(1, Int(a.rounded())))))
                .font(.callout.bold().monospacedDigit()).foregroundStyle(.blue)
        } else {
            Text("Ângulo ainda não detectado: a medição fica sem grau. Confira a cor amarela ou informe o ângulo à mão.")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

// MARK: - Aba "Tabela por ângulo"

struct AngleTableView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("BolinhaSoAngulosComDados") private var onlyWithData = true
    @State private var selectedDegree: Int?
    @State private var selectedRuns = Set<Int>()

    var body: some View {
        let bins = model.angleBins
        let shown = onlyWithData ? bins.filter { $0.count > 0 } : bins
        HSplitView {
            VStack(spacing: 0) {
                header(bins)
                Table(shown, selection: $selectedDegree) {
                    Group {
                        TableColumn("Ângulo") { (b: AngleBin) in Text("\(b.degree)°").bold().monospacedDigit() }.width(56)
                        TableColumn("Nº") { (b: AngleBin) in Text(b.count > 0 ? "\(b.count)" : "—").monospacedDigit() }.width(36)
                        TableColumn("ωR/v médio") { (b: AngleBin) in ratioText(b.mean).bold() }.width(min: 70, ideal: 84)
                        TableColumn("Desvio") { (b: AngleBin) in Text(fmt(b.sd)).monospacedDigit() }.width(min: 50, ideal: 60)
                        TableColumn("Mín") { (b: AngleBin) in ratioText(b.min) }.width(min: 50, ideal: 60)
                        TableColumn("Máx") { (b: AngleBin) in ratioText(b.max) }.width(min: 50, ideal: 60)
                    }
                    Group {
                        TableColumn("v P1 média") { (b: AngleBin) in Text(fmt(b.meanV[0], "%.3f m/s")).monospacedDigit() }
                        TableColumn("v P2 média") { (b: AngleBin) in Text(fmt(b.meanV[1], "%.3f m/s")).monospacedDigit() }
                        TableColumn("v P3 média") { (b: AngleBin) in Text(fmt(b.meanV[2], "%.3f m/s")).monospacedDigit() }
                        TableColumn("Sem desliz.") { (b: AngleBin) in
                            Text(b.rollingPercent.map { String(format: "%d/%d (%.0f%%)", b.rollingCount, b.ratios.count, $0) } ?? "—")
                                .monospacedDigit()
                        }
                        .width(min: 80, ideal: 100)
                        TableColumn("Classificação (média)") { (b: AngleBin) in
                            if b.count > 0 {
                                let c = model.classify(b.mean)
                                Text(c.rawValue).foregroundStyle(classColor(c)).bold()
                            } else {
                                Text("")
                            }
                        }
                        .width(min: 120, ideal: 200)
                    }
                }
                .overlay {
                    if shown.isEmpty {
                        Text("Nenhuma medição com ângulo ainda.\nFaça descidas na aba \"Medições\": cada uma entra aqui, na linha do seu grau.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minWidth: 640)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox("ωR/v × ângulo da rampa") { AngleChart(bins: bins).frame(height: 300).padding(6) }
                    GroupBox("Conclusão parcial") { conclusion(bins).frame(maxWidth: .infinity, alignment: .leading) }
                    GroupBox(selectedDegree.map { "Medições em \($0)°" } ?? "Medições do grau") { detail(bins) }
                }
                .padding(12)
            }
            .frame(minWidth: 360, idealWidth: 440, maxWidth: 620)
        }
        .onChange(of: selectedDegree) { selectedRuns.removeAll() }
    }

    private func header(_ bins: [AngleBin]) -> some View {
        HStack {
            Text("Resultados por grau (1° a 90°)").font(.headline)
            Text("\(bins.filter { $0.count > 0 }.count) graus com medições · \(model.runs.count) medições")
                .font(.caption).foregroundStyle(.secondary)
            if model.runsWithoutAngle > 0 {
                Text("· \(model.runsWithoutAngle) sem ângulo").font(.caption).foregroundStyle(.orange)
                    .help("Medições feitas sem ângulo detectado. Selecione-as na aba Medições e use \"Alterar ângulo…\".")
            }
            Spacer()
            Toggle("Só graus com medições", isOn: $onlyWithData)
            Menu("Exportar CSV") {
                Button("Tabela por ângulo (só graus com medições)…") { model.exportAngleCSV(onlyWithData: true) }
                Button("Tabela por ângulo (1° a 90°)…") { model.exportAngleCSV(onlyWithData: false) }
            }
            .fixedSize()
            .disabled(model.runs.isEmpty)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    @ViewBuilder private func conclusion(_ bins: [AngleBin]) -> some View {
        let data = bins.filter { $0.mean != nil }
        let lo = model.config.lowerLimit, hi = model.config.upperLimit
        let rolling = data.filter { model.classify($0.mean) == .rolling }.map(\.degree)
        let slipping = data.filter { model.classify($0.mean) == .slipping }.map(\.degree)
        VStack(alignment: .leading, spacing: 4) {
            if data.isEmpty {
                Text("Sem dados ainda.").foregroundStyle(.secondary)
            } else {
                if let maxR = rolling.max() {
                    Text("Sem deslizamento (média entre \(fmt(lo, "%g")) e \(fmt(hi, "%g"))) até **\(maxR)°**.")
                } else {
                    Text("Nenhum grau com média de rolamento sem deslizamento.")
                }
                if let minS = slipping.min() {
                    Text("Deslizamento (média < \(fmt(lo, "%g"))) a partir de **\(minS)°**.")
                    if let maxR = rolling.max(), minS < maxR {
                        Text("Há sobreposição entre \(minS)° e \(maxR)°: faça mais descidas nesses graus.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                } else {
                    Text("Nenhum grau com deslizamento ainda: teste ângulos maiores.").foregroundStyle(.secondary)
                }
                Text("Pela classificação da média de cada grau. Ajuste os limites na aba Medições.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func detail(_ bins: [AngleBin]) -> some View {
        if let d = selectedDegree, let b = bins.first(where: { $0.degree == d }), b.count > 0 {
            let runs = model.runs.filter { b.runIDs.contains($0.id) }
            VStack(alignment: .leading, spacing: 6) {
                Table(runs, selection: $selectedRuns) {
                    TableColumn("#") { (r: Run) in Text("\(r.id)").monospacedDigit() }.width(32)
                    TableColumn("Ângulo") { (r: Run) in Text(fmt(r.rampAngleDeg, "%.2f°")).monospacedDigit() }.width(60)
                    TableColumn("ωR/v") { (r: Run) in ratioText(r.summaryRatio) }.width(56)
                    TableColumn("v P2") { (r: Run) in Text(fmt(r.point(1)?.v, "%.3f")).monospacedDigit() }.width(56)
                    TableColumn("Classificação") { (r: Run) in
                        let c = model.classify(r.summaryRatio)
                        Text(c.rawValue).foregroundStyle(classColor(c))
                    }
                }
                .frame(height: 200)
                HStack {
                    Button("Alterar ângulo…") { model.askAngle(for: selectedRuns); selectedRuns.removeAll() }
                        .disabled(selectedRuns.isEmpty)
                    Button("Apagar selecionadas") { model.deleteRuns(selectedRuns); selectedRuns.removeAll() }
                        .disabled(selectedRuns.isEmpty)
                }
            }
        } else {
            Text("Clique numa linha da tabela para ver as medições daquele grau.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func ratioText(_ v: Double?) -> Text {
        let t = Text(fmt(v, "%.3f")).monospacedDigit()
        return v == nil ? t : t.foregroundColor(classColor(model.classify(v)))
    }
}

/// Pontos: cada medição. Linha e barras: média ± desvio de cada grau. Faixa verde: sem deslizamento.
struct AngleChart: View {
    @EnvironmentObject var model: AppModel
    let bins: [AngleBin]

    private struct P: Identifiable { let id: Int; let deg: Double; let ratio: Double }

    var body: some View {
        let data = bins.filter { $0.mean != nil }
        let pts: [P] = model.runs.compactMap { r in
            guard let a = r.rampAngleDeg, let q = r.summaryRatio, q.isFinite else { return nil }
            return P(id: r.id, deg: a, ratio: q)
        }
        let lo = model.config.lowerLimit, hi = model.config.upperLimit
        let degs = data.map { Double($0.degree) } + pts.map(\.deg)
        let xMin = max(0, (degs.min() ?? 0) - 2), xMax = min(91, (degs.max() ?? 30) + 2)
        if data.isEmpty {
            Text("O gráfico aparece quando houver medições com ângulo.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart {
                RectangleMark(xStart: .value("a", xMin), xEnd: .value("b", xMax),
                              yStart: .value("lo", lo), yEnd: .value("hi", hi))
                    .foregroundStyle(.green.opacity(0.12))
                RuleMark(y: .value("ideal", 1.0)).foregroundStyle(.green.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                ForEach(pts) { p in
                    PointMark(x: .value("Ângulo (°)", p.deg), y: .value("ωR/v", p.ratio))
                        .foregroundStyle(.gray.opacity(0.5)).symbolSize(18)
                }
                ForEach(data) { b in
                    if let m = b.mean, let sd = b.sd {
                        RuleMark(x: .value("Ângulo (°)", Double(b.degree)),
                                 yStart: .value("−σ", m - sd), yEnd: .value("+σ", m + sd))
                            .foregroundStyle(.blue.opacity(0.7))
                    }
                    LineMark(x: .value("Ângulo (°)", Double(b.degree)), y: .value("ωR/v", b.mean ?? 0))
                        .foregroundStyle(.blue)
                    PointMark(x: .value("Ângulo (°)", Double(b.degree)), y: .value("ωR/v", b.mean ?? 0))
                        .foregroundStyle(classColor(model.classify(b.mean))).symbolSize(60)
                }
            }
            .chartXScale(domain: xMin...xMax)
            .chartXAxisLabel("Ângulo da rampa (°)")
            .chartYAxisLabel("ωR/v")
        }
    }
}
