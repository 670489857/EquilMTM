import SwiftUI
import EquilMTMKit

/// 版式与 equil-controller 的概览页一致：
/// 状态横幅 → 一张两列表 → 泵实物图 → 六个方格按钮。
struct OverviewView: View {
    @ObservedObject var model: PumpViewModel
    @Binding var route: Route?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let banner = bannerContent {
                    bannerView(banner)
                }
                infoTable
                PumpIllustration()
                actionTiles
                hintText
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
        .background(AapsUI.background)
    }

    // MARK: - 横幅

    private struct Banner {
        var text: String
        var level: StatusLevel
    }

    private var bannerContent: Banner? {
        if !model.connected {
            return Banner(text: "还没连接泵。点「扫描连接」搜索附近的泵并选中，连接后才会显示实时状态。",
                          level: .warning)
        }
        switch model.mode {
        case .stop:     return Banner(text: "泵已停止输注（STOP）", level: .critical)
        case .suspend:  return Banner(text: "泵已暂停输注（SUSPEND）", level: .warning)
        default:        return nil
        }
    }

    private func bannerView(_ banner: Banner) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let symbol = banner.level.symbolName {
                Image(systemName: symbol)
                    .font(.footnote)
                    .foregroundStyle(banner.level.valueColor)
            }
            Text(banner.text)
                .font(.subheadline)
                .foregroundStyle(banner.level == .critical ? Color.red
                                 : (banner.level == .warning ? Color.orange : Color.primary))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(banner.level.containerBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 表格

    private struct Row {
        var label: String
        var value: String
        var level: StatusLevel = .unspecified
        var valueTint: Color? = nil
    }

    private var infoTable: some View {
        let items = rows
        return GeometryReader { geo in
            let labelWidth = (geo.size.width * 0.40).rounded()
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, row in
                    TableRow(label: row.label,
                             value: row.value,
                             level: row.level,
                             valueTint: row.valueTint,
                             labelWidth: labelWidth,
                             showsBottomLine: index < items.count - 1)
                }
            }
        }
        .frame(height: TableRow.height * CGFloat(items.count))
        .background(AapsUI.card)
        .clipShape(RoundedRectangle(cornerRadius: AapsUI.corner, style: .continuous))
    }

    private var rows: [Row] {
        var out: [Row] = []
        out.append(Row(label: "序列号", value: dash(model.serialNumber)))
        out.append(Row(label: "固件版本", value: dash(model.firmwareVersion)))

        let (modeText, modeLevel): (String, StatusLevel) = {
            guard model.connected else { return ("-", .unspecified) }
            switch model.mode {
            case .run:     return ("运行中", .success)
            case .suspend: return ("已暂停", .warning)
            case .stop:    return ("已停止", .critical)
            case nil:      return ("-", .unspecified)
            }
        }()
        let modeTint: Color? = {
            switch modeLevel {
            case .warning, .critical: return nil
            default: return .green
            }
        }()
        out.append(Row(label: "运行模式", value: modeText, level: modeLevel, valueTint: modeTint))
        out.append(Row(label: "最后连接", value: Self.dateTimeText(model.lastDataTime)))
        out.append(Row(label: "电池", value: model.batteryPercent.map { "\($0)%" } ?? "-",
                       level: batteryLevel(model.batteryPercent)))
        out.append(Row(label: "胰岛素储药器",
                       value: model.reservoirUnits.map { "\($0) U" } ?? "-",
                       level: reservoirLevel(model.reservoirUnits)))
        out.append(Row(label: "基础速率",
                       value: model.baseBasalRate.map { String(format: "%.3f U/h", $0) } ?? "-"))
        out.append(Row(label: "临时基础速率", value: model.tempBasalSummary ?? "-"))
        if let bolus = model.lastBolus {
            out.append(Row(label: "最后一次注射",
                           value: String(format: "%.2f U · %@", bolus.units, Self.timeText(bolus.at))))
        } else {
            out.append(Row(label: "最后一次注射", value: "-"))
        }
        out.append(Row(label: "版本", value: AppInfo.versionText))
        return out
    }

    private func dash(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "-" }
        return s
    }

    private func batteryLevel(_ p: Int?) -> StatusLevel {
        guard let p else { return .unspecified }
        if p <= 10 { return .critical }
        if p <= 25 { return .warning }
        return .unspecified
    }

    private func reservoirLevel(_ u: Int?) -> StatusLevel {
        guard let u else { return .unspecified }
        if u <= 5 { return .critical }
        if u <= 20 { return .warning }
        return .unspecified
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy/MM/dd HH:mm:ss"; return f
    }()

    private static func timeText(_ d: Date?) -> String {
        guard let d else { return "-" }
        return clockFormatter.string(from: d)
    }

    private static func dateTimeText(_ d: Date?) -> String {
        guard let d else { return "-" }
        return dateTimeFormatter.string(from: d)
    }

    // MARK: - 方格按钮

    private var actionTiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                  spacing: 10) {
            if model.paired {
                TileAction(title: "扫描连接", systemImage: "antenna.radiowaves.left.and.right",
                           tint: .orange) {
                    route = .scanner
                }
            } else {
                TileAction(title: "配对 EQUIL", systemImage: "link",
                           tint: .orange) {
                    route = .pair
                }
            }

            switch model.mode {
            case .suspend:
                TileAction(title: "恢复输注", systemImage: "play.fill",
                           tint: .green, enabled: model.connected) {
                    model.setRun(.run)
                }
            case .stop, nil:
                TileAction(title: "设为运行中", systemImage: "play.fill",
                           tint: .green, enabled: model.connected) {
                    model.setRun(.run)
                }
            case .run:
                TileAction(title: "暂停输注", systemImage: "pause.fill",
                           tint: .orange, enabled: model.connected) {
                    model.setRun(.suspend)
                }
            }

            TileAction(title: "换敷贴", systemImage: "arrow.triangle.2.circlepath",
                       tint: AapsUI.accent, enabled: model.paired && model.connected) {
                route = .change
            }
            TileAction(title: "设置", systemImage: "gearshape",
                       tint: AapsUI.accent) {
                route = .settings
            }
            TileAction(title: "历史", systemImage: "clock.arrow.circlepath",
                       tint: AapsUI.accent) {
                route = .history
            }
            TileAction(title: "刷新", systemImage: "arrow.clockwise",
                       tint: AapsUI.accent, enabled: model.connected) {
                model.refreshStatus()
            }
            TileAction(title: "断开", systemImage: "bolt.slash",
                       tint: .red, enabled: model.connected) {
                model.disconnect()
            }
        }
    }

    private var hintText: some View {
        Group {
            if !model.connected {
                Text("请选择「配对 EQUIL」开始添加微泰泵。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
        }
    }
}
