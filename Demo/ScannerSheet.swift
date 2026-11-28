import SwiftUI
import EquilMTMKit

struct ScannerSheet: View {
    @ObservedObject var model: PumpViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: model.showAllDevices
                              ? "exclamationmark.triangle.fill"
                              : "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(model.showAllDevices ? .orange : .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.showAllDevices ? "诊断模式：显示全部蓝牙设备" : "只显示 EQ 开头的设备")
                                .font(.subheadline.weight(.medium))
                            Text(model.showAllDevices
                                 ? "附近的手环、耳机、音箱都会出现，请只认 EQ 开头的名字。"
                                 : "名称不以 EQ 开头的设备已被隐藏。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Toggle("显示全部设备", isOn: $model.showAllDevices)
                    HStack {
                        Text("状态")
                        Spacer()
                        Text(model.stateText).foregroundStyle(.secondary)
                    }
                }

                Section {
                    if model.visibleDevices.isEmpty {
                        emptyState
                    } else {
                        ForEach(model.visibleDevices) { dev in
                            Button { model.connect(dev) } label: { row(dev) }
                                .buttonStyle(.plain)
                        }
                    }
                } header: {
                    HStack {
                        Text(model.showAllDevices ? "附近 BLE 设备" : "附近的 EQ 泵")
                        Spacer()
                        Text("\(model.visibleDevices.count) / \(model.devices.count) 台")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("点一下要连接的泵。连上后回概览页点「刷新」读状态。")
                }

                if !model.debugLines.isEmpty {
                    Section("诊断（蓝牙原始事件）") {
                        ForEach(model.debugLines.indices, id: \.self) { i in
                            Text(model.debugLines[i]).font(.caption2.monospaced())
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("扫描设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        if model.scanning { model.stopScan() }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.scanning ? "停止" : "扫描") {
                        if model.scanning { model.stopScan() } else { model.scan() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Text(AppInfo.versionText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear {
                if !model.scanning { model.scan() }
            }
            .onDisappear {
                if model.scanning { model.stopScan() }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if model.scanning {
                    ProgressView()
                }
                Text(model.scanning ? "扫描中…" : "尚未扫描")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !model.scanning {
                Text(model.showAllDevices
                     ? "点右上角「扫描」列出附近全部蓝牙设备。"
                     : "点右上角「扫描」查找泵。若一台都没有：确认泵已开机、距离 1 米内。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ dev: PumpDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: dev.isEquilNamed ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                .foregroundStyle(dev.isEquilNamed ? .green : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(dev.name)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(dev.isEquilNamed ? .green : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(dev.isEquilNamed ? "EQ 前缀" : "名字不含 EQ")
                    .font(.caption2)
                    .foregroundStyle(dev.isEquilNamed ? Color.secondary : Color.orange)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(dev.rssi) dBm")
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(dev.rssi < -80 ? .secondary : .primary)
                if model.selectedID == dev.id {
                    Text("已选").font(.caption2).foregroundStyle(AapsUI.accent)
                }
            }
        }
    }
}
