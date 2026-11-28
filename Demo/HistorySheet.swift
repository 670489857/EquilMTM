import SwiftUI
import EquilMTMKit

struct HistorySheet: View {
    @ObservedObject var model: PumpViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.records.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text("还没有历史记录")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("点右上角「读一条」从泵里逐条取。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AapsUI.background)
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(model.records.indices, id: \.self) { i in
                                row(model.records[i])
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(AapsUI.background)
                }
            }
            .navigationTitle("历史记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("读一条") { model.readHistory() }
                        .disabled(!model.connected)
                }
            }
        }
    }

    private func row(_ r: HistoryRecord) -> some View {
        AapsCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(String(format: "%04d/%02d/%02d %02d:%02d:%02d",
                                r.year, r.month, r.day, r.hour, r.minute, r.second))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                    Spacer()
                    Text("type \(r.eventType)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    InfoRow(label: "级别", value: "\(r.eventLevel)")
                    InfoRow(label: "数据", value: "\(r.eventData)")
                }
                Text("port \(r.eventPort) · p \(r.parameterShorts.map(String.init).joined(separator: ","))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
