import SwiftUI
import EquilMTMKit

struct SettingsSheet: View {
    @ObservedObject var model: PumpViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var bolusUnits = ""
    @State private var extUnits = "0"
    @State private var extMinutes = "60"
    @State private var tempRate = "1.0"
    @State private var tempMinutes = "30"
    @State private var primeUnits = "2.0"

    @State private var pendingConfirm: ConfirmKind?

    enum ConfirmKind: Identifiable {
        case bolus(total: Double, extended: Double, minutes: Int)
        case prime(units: Double)
        case basal(rates: [Double])
        case temp(rate: Double, minutes: Int)

        var id: String {
            switch self {
            case .bolus(let t, let e, let m): return "b\(t)-\(e)-\(m)"
            case .prime(let u): return "p\(u)"
            case .basal(let r): return "b\(r.reduce(0, +))"
            case .temp(let r, let m): return "t\(r)-\(m)"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    bolusCard
                    tempBasalCard
                    primeCard
                    runModeCard
                    basalCard
                    settingCard
                    logCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .background(AapsUI.background)
            .navigationTitle("参数设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Text(AppInfo.versionText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .alert(item: $pendingConfirm) { kind in
                switch kind {
                case let .bolus(total, extended, minutes):
                    return Alert(title: Text("确认大剂量"),
                                 message: Text(extended > 0
                                     ? String(format: "总量 %.2f U，其中扩展 %.2f U / %d 分钟", total, extended, minutes)
                                     : String(format: "立即推注 %.2f U", total)),
                                 primaryButton: .destructive(Text("确认下发")) {
                                     model.deliverBolus(total: total, extended: extended, minutes: minutes)
                                     bolusUnits = ""
                                     extUnits = "0"
                                 },
                                 secondaryButton: .cancel(Text("取消")))
                case let .prime(units):
                    return Alert(title: Text("确认排气"),
                                 message: Text(String(format: "排气 %.2f U", units)),
                                 primaryButton: .destructive(Text("确认下发")) {
                                     model.prime(units: units)
                                 },
                                 secondaryButton: .cancel(Text("取消")))
                case let .basal(rates):
                    let total = rates.reduce(0, +)
                    return Alert(title: Text("确认写入基础率"),
                                 message: Text(String(format: "48 段合计 %.2f U/天。写错会直接影响输注，确认无误再下发。", total)),
                                 primaryButton: .destructive(Text("确认写入")) {
                                     model.setBasal(rates)
                                 },
                                 secondaryButton: .cancel(Text("取消")))
                case let .temp(rate, minutes):
                    return Alert(title: Text("确认临时基础率"),
                                 message: Text(String(format: "%.2f U/h × %d 分钟", rate, minutes)),
                                 primaryButton: .destructive(Text("确认下发")) {
                                     model.setTemp(rate: rate, minutes: minutes)
                                 },
                                 secondaryButton: .cancel(Text("取消")))
                }
            }
        }
    }

    // MARK: - 大剂量

    private var bolusCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "大剂量", caption: "步长 0.025 U · 泵内 bolusRatio \(model.bolusRatio)")
                HStack(spacing: 10) {
                    FieldShell {
                        TextField("0.00", text: $bolusUnits)
                            .keyboardType(.decimalPad)
                    }
                    Text("U").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    FieldShell {
                        TextField("0", text: $extUnits)
                            .keyboardType(.decimalPad)
                    }
                    Text("扩展 U").font(.system(size: 12)).foregroundStyle(.secondary)
                    FieldShell {
                        TextField("60", text: $extMinutes)
                            .keyboardType(.numberPad)
                    }
                    Text("分钟").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    smallButton("输注") {
                        let total = Double(bolusUnits.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let ext = Double(extUnits.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let mins = Int(extMinutes) ?? 0
                        guard total > 0 else { return }
                        pendingConfirm = .bolus(total: total, extended: min(ext, total), minutes: ext > 0 ? mins : 0)
                    }
                    smallButton("停止输注", tint: .red) {
                        model.stopBolus()
                    }
                }
                Text(hintText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hintText: String {
        let total = Double(bolusUnits) ?? 0
        guard total > 0 else { return "输入总量后再点「输注」。扩展量留 0 就是立即推注。" }
        let sentenced = total * 1000
        return String(format: "将下发 %d 个 0.001U 单位，泵侧按 0.025U 量化", Int(sentenced))
    }

    // MARK: - 临时基础率

    private var tempBasalCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "临时基础率", caption: "0.00 - 10.00 U/h · 0 - 240 分钟")
                HStack(spacing: 10) {
                    FieldShell {
                        TextField("1.0", text: $tempRate)
                            .keyboardType(.decimalPad)
                    }
                    Text("U/h").font(.system(size: 12)).foregroundStyle(.secondary)
                    FieldShell {
                        TextField("30", text: $tempMinutes)
                            .keyboardType(.numberPad)
                    }
                    Text("分钟").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                smallButton("下发临时基础率", enabled: model.connected) {
                    let rate = Double(tempRate) ?? 0
                    let mins = Int(tempMinutes) ?? 0
                    guard mins > 0 else { return }
                    pendingConfirm = .temp(rate: rate, minutes: mins)
                }
            }
        }
    }

    // MARK: - 排气

    private var primeCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "排气 / 回填", caption: "排气量按 amount × 4 / 25 换算")
                HStack(spacing: 10) {
                    FieldShell {
                        TextField("2.0", text: $primeUnits)
                            .keyboardType(.decimalPad)
                    }
                    Text("U").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    smallButton("排气") {
                        let units = Double(primeUnits) ?? 0
                        guard units > 0 else { return }
                        pendingConfirm = .prime(units: units)
                    }
                    smallButton("回填（更换储药器）", tint: .orange) {
                        model.rewind()
                    }
                }
            }
        }
    }

    // MARK: - 运行模式

    private var runModeCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    CardTitle(title: "运行模式")
                    Spacer(minLength: 12)
                    ValuePill(text: modeLabel)
                }
                HStack(spacing: 10) {
                    smallButton("运行", enabled: model.connected) { model.setRun(.run) }
                    smallButton("暂停", tint: .orange, enabled: model.connected) { model.setRun(.suspend) }
                    smallButton("停止", tint: .red, enabled: model.connected) { model.setRun(.stop) }
                }
            }
        }
    }

    private var modeLabel: String {
        switch model.mode {
        case .run: return "运行中"
        case .suspend: return "已暂停"
        case .stop: return "已停止"
        case nil: return "-"
        }
    }

    // MARK: - 基础率

    private var basalCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(title: "基础率", caption: "48 段 × 30 分钟 · 0.001 U/h")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
                          spacing: 6) {
                    ForEach(0..<48, id: \.self) { i in
                        Text(String(format: "%.2f", model.basalRates[i]))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(model.basalRates[i] > 0 ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(AapsUI.softBlue.opacity(0.5))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                HStack(spacing: 10) {
                    smallButton("读基础率", enabled: model.connected) { model.readBasal() }
                    smallButton("按当前值写入", tint: .orange, enabled: model.connected) {
                        pendingConfirm = .basal(rates: model.basalRates)
                    }
                }
            }
        }
    }

    // MARK: - 泵设置

    private var settingCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(title: "泵设置", caption: "设置项读回值（下标与 SDK 一致）")
                if model.settings.isEmpty {
                    Text("还没有读回。回概览页点「刷新」。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(SettingIndex.allCases, id: \.rawValue) { index in
                        if let value = model.settings[index] {
                            InfoRow(label: settingLabel(index), value: "\(value)")
                        }
                    }
                }
                smallButton("读取设置", enabled: model.connected) { model.readSetting() }
            }
        }
    }

    private func settingLabel(_ index: SettingIndex) -> String {
        switch index {
        case .expirationTime: return "到期时间"
        case .autoOffTime: return "自动关机"
        case .reservoirLowLimit: return "低药量阈值"
        case .quickBolusStep: return "快推步长"
        case .occlusionLimit: return "阻塞阈值"
        case .unitAmount: return "单位量"
        case .basalRateLimit: return "最大基础率"
        case .bolusAmountLimit: return "最大大剂量"
        case .bolusStep: return "大剂量步长"
        case .bolusRatio: return "大剂量比例"
        case .acknowledgement: return "应答设置"
        }
    }

    // MARK: - 日志

    private var logCard: some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "日志", caption: "最近 20 条")
                ForEach(Array(model.log.prefix(20)), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func smallButton(_ title: String, tint: Color = AapsUI.accent,
                             enabled: Bool = true,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(tint.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}
