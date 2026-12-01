import SwiftUI
import EquilMTMKit

/// 换敷贴向导，对应 equil-controller 的 wizardChange：
/// changeInsulin（推杆退回）→ assemble（装配）→ fill（排气）→ confirm（确认）
struct ChangeWizardView: View {
    @ObservedObject var model: PumpViewModel

    enum Step: Int, CaseIterable {
        case changeInsulin, assemble, fill, confirm

        var title: String {
            switch self {
            case .changeInsulin: return "推杆退回"
            case .assemble:      return "装配"
            case .fill:          return "排气"
            case .confirm:       return "确认换敷贴"
            }
        }
    }

    @State private var step: Step = .changeInsulin
    @State private var primeOnce: Double = 2.0
    @State private var confirmRetract = false
    @State private var primeCooldown = false

    private var steps: [Step] { Step.allCases }

    var body: some View {
        VStack(spacing: 0) {
            StepProgressIndicator(current: step.rawValue + 1, total: steps.count)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(step.title)
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    stepBody(step)
                    statusLine
                }
                .padding(20)
            }

            bottomBar
        }
        .background(AapsUI.background)
        .alert("确认推杆退回？", isPresented: $confirmRetract) {
            Button("取消", role: .cancel) {}
            Button("退回", role: .destructive) {
                model.rewind { ok in if ok { step = .assemble } }
            }
        } message: {
            Text("会真的驱动推杆。先把泵从身上取下，再继续。")
        }
    }

    @ViewBuilder
    private func stepBody(_ kind: Step) -> some View {
        switch kind {
        case .changeInsulin:
            VStack(alignment: .leading, spacing: 12) {
                AapsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        CardTitle(title: "换敷贴前")
                        Bullet("先把泵从身上取下，撕掉旧敷贴。")
                        Bullet("点下面的「推杆退回」，等推杆走到底（约十几秒）。")
                        Bullet("退回后取下旧储药器，装入新储药器和电池。")
                        Bullet("退回后泵会变成「已停止」，这是正常的 —— 排气完成后会自动切回运行中。")
                    }
                }
                Callout(text: "退回会真的驱动推杆，先把泵从身上取下再点。", level: .critical)
            }

        case .assemble:
            VStack(alignment: .leading, spacing: 12) {
                AapsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        CardTitle(title: "需要准备")
                        Bullet("新储药器（胰岛素回温到室温，避免气泡）。")
                        Bullet("新敷贴 / 软针，泵体暂不贴到身上。")
                        Bullet("新电池，装好后泵会自检。")
                        Bullet("手机蓝牙打开，泵在 1 米内。")
                    }
                }
                Callout(text: "装储药器时先把推杆推到底再旋紧，别让空气留在管路里。", level: .warning)
            }

        case .fill:
            VStack(alignment: .leading, spacing: 12) {
                if model.paired {
                    InfoRow(label: "已配对", value: model.deviceName ?? "—")
                } else {
                    Callout(text: "还没有配对成功，排气会被泵拒绝。回到配对向导重新输密码。", level: .critical)
                }

                AapsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        CardTitle(title: "排气")
                        Text("每按一次推进 \(String(format: "%.2f", primeOnce)) U，多按几次直到针尖见到胰岛素。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button {
                                primeOnce = max(0.5, primeOnce - 0.5)
                            } label: {
                                Text("−").font(.system(size: 18, weight: .semibold))
                                    .frame(width: 38, height: 34)
                                    .background(AapsUI.accent.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Text(String(format: "%.2f U", primeOnce))
                                .font(.system(size: 16, weight: .medium, design: .rounded))
                                .frame(maxWidth: .infinity)

                            Button {
                                primeOnce = min(10, primeOnce + 0.5)
                            } label: {
                                Text("+").font(.system(size: 18, weight: .semibold))
                                    .frame(width: 38, height: 34)
                                    .background(AapsUI.accent.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(AapsUI.accent)

                        smallButton(model.changeBusy ? "推进中…" : (primeCooldown ? "等待泵响应…" : "开始排气")) {
                            guard !primeCooldown else { return }
                            model.prime(units: primeOnce)
                            primeCooldown = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { primeCooldown = false }
                        }
                        .disabled(model.changeBusy || primeCooldown || !model.connected || !model.paired)

                        InfoRow(label: "本次已排气",
                                value: model.primeUnitsTotal > 0
                                    ? String(format: "%.2f U", model.primeUnitsTotal) : "—")
                    }
                }

                Callout(text: "泵此时必须离体，针头朝上、不接触任何物体。排气会把胰岛素推出来。", level: .critical)
            }

        case .confirm:
            VStack(alignment: .leading, spacing: 12) {
                InfoRow(label: "设备", value: model.deviceName ?? "—")
                InfoRow(label: "运行模式", value: modeText)
                InfoRow(label: "本次排气",
                        value: model.primeUnitsTotal > 0
                            ? String(format: "%.2f U", model.primeUnitsTotal) : "—")
                InfoRow(label: "敷贴", value: "已更换")
                Callout(text: "点「完成换敷贴」会把泵切到运行中。确认针头已经埋好、敷贴粘牢再继续。",
                        level: .warning)
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if model.changeBusy {
            HStack(spacing: 8) {
                ProgressView()
                Text(model.changeStatus).font(.footnote).foregroundStyle(.secondary)
            }
        } else if !model.changeStatus.isEmpty {
            Text(model.changeStatus).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var modeText: String {
        switch model.mode {
        case .run: return "运行中（RUN）"
        case .stop: return "已停止（STOP）"
        case .suspend: return "暂停（SUSPEND）"
        case nil: return "未读取"
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if step != .changeInsulin {
                Button("上一步") { goBack() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                    .disabled(model.changeBusy)
            }
            Button(primaryTitle) { goNext() }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
                .disabled(primaryDisabled)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(AapsUI.background)
    }

    private var primaryTitle: String {
        switch step {
        case .changeInsulin: return model.changeBusy ? "退回中…" : "推杆退回"
        case .assemble:      return "下一步"
        case .fill:          return model.primeUnitsTotal > 0 ? "下一步" : "开始排气"
        case .confirm:       return model.changeBusy ? "切换中…" : "完成换敷贴"
        }
    }

    private var primaryDisabled: Bool {
        switch step {
        case .changeInsulin: return model.changeBusy || !model.connected || !model.paired
        case .fill:          return model.changeBusy || !model.connected || !model.paired
        case .confirm:       return model.changeBusy || !model.connected
        default:             return model.changeBusy
        }
    }

    private func goBack() {
        if let prev = Step(rawValue: step.rawValue - 1) { step = prev }
    }

    private func goNext() {
        switch step {
        case .changeInsulin:
            confirmRetract = true

        case .assemble:
            step = .fill

        case .fill:
            if model.primeUnitsTotal <= 0 {
                model.prime(units: primeOnce)
                return
            }
            // 排气完成 → 自动切运行中；停在这一页失败，再点一次重试。
            if model.setRun(.run) { step = .confirm }

        case .confirm:
            if model.setRun(.run) {
                model.changeStatus = ""
                model.primeUnitsTotal = 0
            }
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AapsUI.accent)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(AapsUI.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
