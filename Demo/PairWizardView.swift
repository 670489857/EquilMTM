import SwiftUI
import EquilMTMKit

/// 配对向导，分步结构与 equil-controller 的 WizardView 一致：
/// 进度条 → 标题 → 内容 → 底部按钮。
struct PairWizardView: View {
    @ObservedObject var model: PumpViewModel

    enum Step: Int, CaseIterable {
        case assemble, scanPick, password, confirm

        var title: String {
            switch self {
            case .assemble: return "装配"
            case .scanPick: return "选择泵"
            case .password: return "输入配对密码"
            case .confirm:  return "确认配对"
            }
        }
    }

    @State private var step: Step = .assemble
    @State private var password = ""
    @State private var showAll = false
    @State private var confirmClear = false
    @State private var useHex = false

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
                }
                .padding(20)
            }

            bottomBar
        }
        .background(AapsUI.background)
        .alert("确认清空泵内密码？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { model.clearPassword() }
        } message: {
            Text("会把泵的 model 字段写成 0。之后任何知道设备 ID 的控制器都能直连，原密码失效。")
        }
    }

    @ViewBuilder
    private func stepBody(_ kind: Step) -> some View {
        switch kind {
        case .assemble:
            VStack(alignment: .leading, spacing: 12) {
                Callout(text: "把泵贴在身上之前，先在体外完成配对。泵开机后保持 1 米内。", level: .warning)
                AapsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        CardTitle(title: "需要准备")
                        Bullet("泵已装电池并开机（指示灯闪烁）")
                        Bullet("手机蓝牙打开，App 已获得蓝牙权限")
                        Bullet("泵没有被别的控制器（泵控制器 / 另一台手机）连着")
                    }
                }
            }

        case .scanPick:
            VStack(alignment: .leading, spacing: 12) {
                AapsCard {
                    VStack(spacing: 8) {
                        Toggle("显示全部蓝牙设备（诊断用）", isOn: $showAll)
                            .font(.system(size: 14))
                        HStack(spacing: 10) {
                            smallButton(model.scanning ? "停止扫描" : "开始扫描") {
                                if model.scanning { model.stopScan() } else { model.scan() }
                            }
                        }
                        Text(model.scanning ? "扫描中…" : "已发现 \(model.visibleDevices.count) 台 · 泵同时只接受一台手机，先关掉原控制器")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                AapsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        let list = showAll ? model.devices : model.visibleDevices
                        if list.isEmpty {
                            Text("列表为空。确认泵已开机，或打开上面的诊断开关看看附近有没有 BLE 设备。")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(list) { dev in
                                Button {
                                    model.connect(dev)
                                } label: {
                                    devRow(dev)
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                }
            }

        case .password:
            VStack(alignment: .leading, spacing: 14) {
                AapsCard {
                    VStack(spacing: 0) {
                        InfoRow(label: "设备", value: model.deviceName ?? "-")
                        Divider()
                        InfoRow(label: "连接状态", value: model.stateText,
                                level: model.connected ? .success : .warning)
                        Divider()
                        InfoRow(label: "泵内密码位",
                                value: model.pumpModelCode.map { "\(model.hexCode($0))（十六进制，= \($0)）" } ?? "-")
                    }
                }
                if !model.connected {
                    Callout(text: "现在没有连接：\(model.stateText)。第 2 步点设备后要等它变成「已连接」再进来。",
                            level: .critical)
                    HStack(spacing: 10) {
                        Button("重试连接") { model.reconnect() }
                            .buttonStyle(.borderedProminent)
                        Button("回上一步") { step = .scanPick }
                            .buttonStyle(.bordered)
                    }
                }

                Button("重新读取泵信息") { model.readDeviceInfo() }
                    .buttonStyle(.bordered)
                    .disabled(!model.connected)

                if !model.debugLines.isEmpty {
                    DisclosureGroup("连接日志（发给开发者看）") {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(model.debugLines.prefix(8)), id: \.self) { line in
                                Text(line)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12))
                }

                if let n = model.deviceName, !n.uppercased().hasPrefix("EQ") {
                    Callout(text: "当前选的是「\(n)」，名字不是 EQ 开头。往非贴敷泵写 EntityDevice 有风险，确认型号后再打开开关。",
                            level: .critical)
                    Toggle("确认这是微泰 MTM-1 贴敷泵", isOn: $model.allowNonEquilWrite)
                        .font(.system(size: 14))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("配对密码（6 位，可留空 = 写 0）")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(password.count)/6")
                            .font(.caption2).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Picker("解析方式", selection: $useHex) {
                        Text("十进制").tag(false)
                        Text("十六进制（AAPS）").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: useHex) { _ in
                        let allowed = useHex ? "0123456789ABCDEF" : "0123456789"
                        password = String(password.uppercased().filter { allowed.contains($0) }.prefix(6))
                    }

                    FieldShell {
                        TextField(useHex ? "6 位 0-9 / A-F" : "6 位数字", text: Binding(
                            get: { password },
                            set: { raw in
                                let allowed = useHex ? "0123456789ABCDEF" : "0123456789"
                                password = String(raw.uppercased()
                                    .filter { allowed.contains($0) }
                                    .prefix(6))
                            }
                        ))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    }
                }

                Text("将写入：\(passwordNumericText)。十进制就是原样数字（123456 → 123456）；十六进制是 AAPS 的 PwdUtils.decode 算法（123456 → 0x123456）。不知道选哪个就看上面「泵内密码位」，它把两种写法都列出来了。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let existing = model.pumpModelCode, existing != 0 {
                    Callout(text: "泵内已有密码 \(model.hexCode(existing))（十六进制，= \(existing)）。这一页只做校验：输入一致才配对成功，输错不写任何字节。",
                            level: .normal)
                    Button("清空泵内密码（危险）") { confirmClear = true }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(model.pairBusy || !model.connected)
                }

                if let prev = model.restorePassword {
                    Callout(text: "泵内密码已从 \(prev) 改成新值。如果输错了，可以一键写回旧值；写回同样会读回校验。",
                            level: .warning)
                    Button("写回旧密码 \(prev)") { model.restorePreviousPassword() }
                        .buttonStyle(.bordered)
                        .disabled(model.pairBusy)
                }

                if !model.pairStatus.isEmpty {
                    Callout(text: model.pairStatus, level: model.paired ? .normal : .warning)
                }
            }

        case .confirm:
            VStack(alignment: .leading, spacing: 12) {
                AapsCard {
                    VStack(spacing: 0) {
                        InfoRow(label: "设备", value: model.deviceName ?? "-")
                        Divider()
                        InfoRow(label: "连接", value: model.stateText,
                                level: model.connected ? .success : .warning)
                        Divider()
                        InfoRow(label: "密码", value: password.isEmpty ? "0（清空）" : passwordNumericText)
                    }
                }
                Callout(text: "配对完成后泵就归这台手机控制，别的控制器连不上。要换回去必须先解绑。", level: .warning)
            }
        }
    }

    private func devRow(_ dev: PumpDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: dev.isEquilNamed ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                .foregroundStyle(dev.isEquilNamed ? .green : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(dev.name)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(dev.isEquilNamed ? .green : .primary)
                    .lineLimit(1)
                Text("\(dev.rssi) dBm")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if model.selectedID == dev.id {
                if model.connected {
                    Text("已连接").font(.caption2).foregroundStyle(.green)
                } else if model.stateText.contains("连接中") || model.stateText.contains("重连") {
                    Text("连接中…").font(.caption2).foregroundStyle(.orange)
                } else {
                    Text("点一下重连").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 10)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if step != .assemble {
                Button("上一步") { goBack() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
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
        case .assemble: return "开始扫描"
        case .scanPick: return model.connected ? "下一步" : "重新扫描"
        case .password: return model.pairBusy ? "校验中…" : (model.paired ? "下一步" : "写入配对")
        case .confirm:  return "完成"
        }
    }

    private var primaryDisabled: Bool {
        switch step {
        case .scanPick: return false
        case .password: return !model.connected || model.pairBusy
        default: return false
        }
    }

    private func goBack() {
        if let prev = Step(rawValue: step.rawValue - 1) { step = prev }
    }

    private func goNext() {
        switch step {
        case .assemble:
            step = .scanPick
            model.scan()
        case .scanPick:
            if model.connected { step = .password } else if !model.scanning { model.scan() }
        case .password:
            if model.paired {
                step = .confirm
            } else if password.isEmpty {
                model.pair(password: 0)
            } else if let value = parsedPassword {
                model.pair(password: value)
            } else {
                model.pairStatus = useHex ? "十六进制只能含 0-9 / A-F" : "十进制只能含 0-9"
            }
        case .confirm:
            model.refreshStatus()
        }
    }

    private var passwordHex: String {
        password.uppercased().filter { "0123456789ABCDEF".contains($0) }
    }

    private var parsedPassword: Int? {
        if password.isEmpty { return 0 }
        return useHex ? Int(password, radix: 16) : Int(password)
    }

    private var passwordNumericText: String {
        guard let v = parsedPassword else { return "格式不对" }
        if useHex {
            return String(format: "0x%@ = %d", password, v)
        }
        return String(format: "%d = 0x%06X", v, v)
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
