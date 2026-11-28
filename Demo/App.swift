import SwiftUI
import EquilMTMKit

@main
struct EquilMTMDemoApp: App {
    var body: some Scene {
        WindowGroup { ContentRootView() }
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }
    static var versionText: String { "\(version) (\(build))" }
}

enum Route: Identifiable {
    case pair
    case change
    case history
    case settings
    case scanner

    var id: String {
        switch self {
        case .pair: return "pair"
        case .change: return "change"
        case .history: return "history"
        case .settings: return "settings"
        case .scanner: return "scanner"
        }
    }
}

final class PumpViewModel: ObservableObject {
    // 连接
    @Published var stateText = "未连接"
    @Published var connected = false
    @Published var scanning = false
    @Published var devices: [PumpDevice] = []
    @Published var selectedID: UUID?
    @Published var showAllDevices = false
    @Published var deviceName: String?

    // 泵数据
    @Published var mode: PumpRunMode?
    @Published var lastDataTime: Date?
    @Published var basalRates: [Double] = Array(repeating: 0, count: 48)
    @Published var tempRate: Double?
    @Published var tempRemainingMinutes: Int?
    @Published var settings: [SettingIndex: Int] = [:]
    @Published var bolusRatio: Int = 1
    @Published var records: [HistoryRecord] = []
    @Published var lastBolus: (units: Double, at: Date)?
    @Published var deviceInfo: Data?
    @Published var pumpModelCode: Int?          // EntityDevice.model：泵里存的密码，0 表示没设
    @Published var pairStatus = ""
    @Published var paired = false

    // 换敷贴向导
    @Published var changeBusy = false
    @Published var changeStatus = ""
    @Published var primeUnitsTotal: Double = 0
    private var opCompletion: ((Bool) -> Void)?
    private var opWatchdog: DispatchWorkItem?
    private var pendingPassword: Int?

    // 日志
    @Published var log: [String] = []
    @Published var debugLines: [String] = []

    let session = PumpSession()

    var visibleDevices: [PumpDevice] {
        showAllDevices ? devices : devices.filter { $0.isEquilNamed }
    }
    var equilCount: Int { devices.filter { $0.isEquilNamed }.count }

    @Published var reservoirUnits: Int?
    @Published var batteryPercent: Int?
    @Published var firmwareVersion: String?
    var serialNumber: String? { deviceName }

    var baseBasalRate: Double? {
        let nonzero = basalRates.filter { $0 > 0 }
        guard !nonzero.isEmpty else { return nil }
        return basalRates.first
    }

    var tempBasalSummary: String? {
        guard let tempRate, let tempRemainingMinutes else { return nil }
        return String(format: "%.2f U/h · 剩 %d 分钟", tempRate, tempRemainingMinutes)
    }

    init() {
        session.onState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .idle:
                    self.stateText = "未连接"; self.connected = false; self.scanning = false
                case .bluetoothOff:
                    self.stateText = "蓝牙未打开"; self.connected = false; self.scanning = false
                case .scanning:
                    self.stateText = "扫描中…"; self.scanning = true
                case .connecting:
                    self.stateText = "连接中…"; self.scanning = false
                case .ready:
                    self.stateText = "已连接"; self.connected = true; self.scanning = false
                    self.lastDataTime = Date()
                case .failed(let reason):
                    self.stateText = "失败：\(reason)"; self.connected = false; self.scanning = false
                }
            }
        }
        session.onDevices = { [weak self] list in
            DispatchQueue.main.async { self?.devices = list }
        }
        session.onDebug = { [weak self] line in
            DispatchQueue.main.async {
                guard let self else { return }
                self.debugLines.insert(line, at: 0)
                if self.debugLines.count > 80 { self.debugLines.removeLast() }
            }
        }
        session.onMessage = { [weak self] message in
            DispatchQueue.main.async { self?.handle(message) }
        }
    }

    func readDeviceInfo() {
        session.send(PumpCommands.readDevice())
        pairStatus = "正在读取泵信息…"
    }

    /// 配对最后一步：把 4 位密码写进泵（0 表示清除密码）
    func pair(password: Int) {
        if let info = deviceInfo {
            session.send(PumpCommands.setDevicePassword(deviceInfo: info, password: password))
            pairStatus = "正在写入配对密码…"
            paired = true
        } else {
            pendingPassword = password
            readDeviceInfo()
        }
    }

    func scan() {
        devices.removeAll()
        append("开始扫描")
        session.scan()
    }
    func stopScan() { session.stopScan() }
    func connect(_ device: PumpDevice) {
        selectedID = device.id
        deviceName = device.name
        session.connect(device)
    }
    func disconnect() {
        session.disconnect()
        connected = false
    }

    func refreshStatus() {
        readMode()
        readBasal()
        readSetting()
        readTemp()
        append("刷新状态")
    }

    func readMode() {
        session.send(PumpCommands.readMode())
    }
    func readBasal() {
        session.send(PumpCommands.readBasalProfile())
    }
    func readSetting() {
        session.send(PumpCommands.readSetting())
    }
    func readTemp() {
        session.send(PumpCommands.readTemporaryProfile())
    }
    func readHistory() {
        var message = PumpCommands.readHistory()
        message.data = HistoryQuery.payload(index: Int32(records.count))
        session.send(message)
    }

    func setRun(_ mode: PumpRunMode) {
        session.send(PumpCommands.setRunMode(mode))
        append("模式 → \(mode)")
    }

    func setBasal(_ rates: [Double]) {
        session.send(PumpCommands.setBasalProfile(rates))
        append("写入基础率")
    }

    func setTemp(rate: Double, minutes: Int) {
        session.send(PumpCommands.setTemporaryBasal(rate: rate, minutes: minutes))
        append(String(format: "临时基础率 %.2f U/h × %d 分钟", rate, minutes))
    }

    func deliverBolus(total: Double, extended: Double, minutes: Int) {
        let plan = EntityCodec.bolusPlan(totalUnits: total, extendedUnits: extended,
                                         intervalSeconds: minutes * 60, bolusRatio: bolusRatio)
        session.send(PumpCommands.setBolus(plan: plan))
        lastBolus = (total, Date())
        append(String(format: "大剂量 %.2fU（扩展 %.2fU/%dmin）a0=%d i0=%d a1=%d i1=%d",
                      total, extended, minutes,
                      plan.immediateMilliUnits * 25, plan.immediatePulses,
                      plan.extendedMilliUnits, plan.intervalSeconds))
    }

    func stopBolus() {
        session.send(PumpCommands.stopBolus())
        append("停止大剂量")
    }

    func prime(units: Double) {
        session.send(PumpCommands.setPriming(units: units))
        primeUnitsTotal += units
        append(String(format: "排气 %.2fU → %d", units, (EntityCodec.milliUnits(units) * 4) / 25))
    }

    /// 推杆退回：等到泵回报（或 30 秒超时）才回调，界面据此决定能不能进下一步。
    func rewind(completion: ((Bool) -> Void)? = nil) {
        guard paired, connected, !changeBusy else {
            changeStatus = "未配对或未连接，先把泵连上"
            completion?(false)
            return
        }
        primeUnitsTotal = 0
        runTracked(PumpCommands.rewind(),
                   status: "已发送推杆退回，等待泵走到底（最长 30 秒）…",
                   done: "推杆已退到底，可以取下旧储药器",
                   completion: completion)
    }

    private func runTracked(_ message: PumpMessage, status: String, done: String,
                            completion: ((Bool) -> Void)?) {
        changeBusy = true
        changeStatus = status
        opCompletion = completion
        session.send(message)
        opWatchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.changeBusy else { return }
            self.changeBusy = false
            self.changeStatus = "命令已发出，但泵 30 秒内没有回报 —— 目视确认推杆已停再继续"
            self.opCompletion?(false)
            self.opCompletion = nil
        }
        opWatchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: item)
    }

    private func finishTracked(_ ok: Bool, _ text: String) {
        guard changeBusy else { return }
        opWatchdog?.cancel(); opWatchdog = nil
        changeBusy = false
        changeStatus = text
        let c = opCompletion; opCompletion = nil
        c?(ok)
    }

    private func handle(_ message: PumpMessage) {
        lastDataTime = Date()
        if changeBusy, message.sourcePort == PumpBus.deliveryPort,
           message.operation == .acknowledge || message.operation == .notify {
            finishTracked(true, message.parameter == DeliveryParameter.rewinding.rawValue
                          ? "推杆已退到底，可以取下旧储药器" : "泵已回报，继续下一步")
        }
        append("收到 op=\(message.operation) param=\(message.parameter) \(message.data.count)B")
        switch (message.operation, message.parameter) {
        case (PumpOperation.get, DeliveryParameter.basalProfile.rawValue):
            parseBasal(message.data)
        case (PumpOperation.get, DeliveryParameter.setting.rawValue):
            if let parsed = EntityCodec.parseSetting(message.data) {
                settings = parsed
                if let ratio = parsed[.bolusRatio], ratio > 0 { bolusRatio = ratio }
            }
        case (PumpOperation.get, DeliveryParameter.mode.rawValue):
            let raw = Int32(littleEndianData: message.data)
            mode = PumpRunMode(rawValue: Int(raw))
            append("运行模式 \(raw)")
        case (PumpOperation.get, DeliveryParameter.temporaryProfile.rawValue):
            parseTemp(message.data)
        case (PumpOperation.get, 0) where message.sourcePort == PumpBus.systemPort:
            if message.data.count >= 20 {
                deviceInfo = message.data
                let model = Int32(littleEndianData: message.data.subdata(in: 8..<12))
                pumpModelCode = Int(model)
                let version = Int32(littleEndianData: message.data.subdata(in: 12..<16))
                if version > 0 { firmwareVersion = "v\(version)" }
                pairStatus = "读到泵信息，密码位=\(model)"
                if let pw = pendingPassword {
                    pendingPassword = nil
                    session.send(PumpCommands.setDevicePassword(deviceInfo: message.data, password: pw))
                    paired = true
                    pairStatus = "已写入配对密码"
                }
            }
        case (_, MonitorParameter.history.rawValue):
            if let record = HistoryRecord.parse(message.data) {
                records.insert(record, at: 0)
                applyStatus(record)
            }
        default:
            // 泵主动上报的监控帧也带同一条 18 字节状态记录
            if message.sourcePort == PumpBus.monitorPort,
               let record = HistoryRecord.parse(message.data) {
                applyStatus(record)
            }
        }
    }

    /// 电量/余量只在泵上报的状态记录里，AAPS 的 MonitorInfo 也是从这里取的。
    private func applyStatus(_ record: HistoryRecord) {
        if let b = record.batteryPercent { batteryPercent = b }
        if let r = record.reservoirUnits { reservoirUnits = r }
    }

    private func parseBasal(_ data: Data) {
        guard data.count >= 96 else { return }
        let b = [UInt8](data)
        basalRates = (0..<48).map { i in
            Double(Int(b[i * 2]) | Int(b[i * 2 + 1]) << 8) / 1000
        }
    }

    private func parseTemp(_ data: Data) {
        guard data.count >= 8 else { return }
        let b = [UInt8](data)
        let amount = Int32(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8
            | UInt32(b[2]) << 16 | UInt32(b[3]) << 24)
        let minutes = Int32(bitPattern: UInt32(b[4]) | UInt32(b[5]) << 8
            | UInt32(b[6]) << 16 | UInt32(b[7]) << 24)
        if amount < 0 {
            tempRate = Double(UInt32(bitPattern: amount) & 0x7FFF_FFFF) / 100
        } else {
            tempRate = Double(amount) / 1000
        }
        tempRemainingMinutes = Int(minutes)
    }

    private func append(_ line: String) {
        log.insert("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium))  \(line)", at: 0)
        if log.count > 60 { log.removeLast() }
    }
}

extension Int32 {
    init(littleEndianData data: Data) {
        let b = [UInt8](data.prefix(4))
        guard b.count == 4 else { self = 0; return }
        self = Int32(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8
            | UInt32(b[2]) << 16 | UInt32(b[3]) << 24)
    }
}

struct PairWizardSheet: View {
    @ObservedObject var model: PumpViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("关闭") { onClose() }
                    .font(.system(size: 16))
                Spacer()
                Text("配对")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(AppInfo.versionText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(AapsUI.background)
            Divider()
            PairWizardView(model: model)
        }
    }
}

struct ChangeWizardSheet: View {
    @ObservedObject var model: PumpViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("关闭") { onClose() }
                    .font(.system(size: 16))
                Spacer()
                Text("换敷贴")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(AppInfo.versionText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(AapsUI.background)
            Divider()
            ChangeWizardView(model: model)
        }
    }
}

struct ContentRootView: View {
    @StateObject private var model = PumpViewModel()
    @State private var route: Route?

    var body: some View {
        NavigationStack {
            OverviewView(model: model, route: $route)
                .navigationTitle("科研3包 \(AppInfo.versionText)")
                .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(item: $route) { route in
            switch route {
            case .pair:
                PairWizardSheet(model: model) { self.route = nil }
            case .change:
                ChangeWizardSheet(model: model) { self.route = nil }
            case .scanner:
                ScannerSheet(model: model)
            case .settings:
                SettingsSheet(model: model)
            case .history:
                HistorySheet(model: model)
            }
        }
    }
}
