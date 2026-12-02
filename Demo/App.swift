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
    @Published var needsOverwriteConfirm = false
    @Published var allowOverwrite = false
    @Published var pairBusy = false
    @Published var pairedDeviceName: String? = UserDefaults.standard.string(forKey: "pairedDeviceName")
    @Published var allowNonEquilWrite = false
    @Published var restorePassword: Int?      // 上一次已知的泵内密码，可一键写回
    private var previousPairPassword: Int?

    // 换敷贴向导
    @Published var changeBusy = false
    @Published var changeStatus = ""
    @Published var primeUnitsTotal: Double = 0
    private var opCompletion: ((Bool) -> Void)?
    private var opWatchdog: DispatchWorkItem?
    private var pendingPairPassword: Int?
    private var pairCheckAttempts = 0
    private var lastDeviceID: String?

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
                    // 连上就读 EntityDevice：配对写保护靠这份档案，不能沿用旧值
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                        guard let self, self.connected else { return }
                        self.session.send(PumpCommands.readDevice())
                    }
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
        guard connected else {
            pairStatus = "未连接，读不到设备信息"
            return
        }
        session.send(PumpCommands.readDevice())
        pairStatus = "正在读取泵信息…"
    }

    /// 配对最后一步：把 4 位密码写进泵（0 表示清除密码）。
    /// 只有读回校验一致才算配对成功，避免界面说已配对、泵其实没接受。
    func pair(password: Int) {
        guard connected else {
            pairStatus = "未连接，不能写泵"
            paired = false
            return
        }
        guard let info = deviceInfo, EntityCodec.deviceInfoValid(info) else {
            pairStatus = "还没读到有效的设备信息（20 字节 EntityDevice），请先重新读取"
            paired = false
            return
        }
        let nameLooksEquil = (deviceName ?? "").uppercased().hasPrefix("EQ")
        if !nameLooksEquil && !allowNonEquilWrite {
            pairStatus = "设备名不是 EQ 开头，可能不是贴敷泵。确认这台确实是 MTM-1 再勾选下面的开关"
            paired = false
            return
        }
        guard let id = EntityCodec.deviceIdentifier(info),
              id == lastDeviceID else {
            pairStatus = "设备 ID 与本次连接不一致，已拒绝写入"
            paired = false
            return
        }
        // 严格照 AAPS EquilPump.bind()：model==0 才写；非 0 只做“校验”，永不覆盖
        if let existing = pumpModelCode, existing != 0 {
            if existing == password {
                paired = true
                pairedDeviceName = deviceName
                UserDefaults.standard.set(deviceName, forKey: "pairedDeviceName")
                pairStatus = "密码匹配（\(hexCode(existing))），已配对；泵里不需要改任何东西"
            } else {
                paired = false
                if password == 0 {
                    pairStatus = "泵内已有密码 \(hexCode(existing))，必须输它才能配对。留空不会清空；要清空请点下面的红色按钮"
                } else {
                    pairStatus = "密码有误：泵内是 \(hexCode(existing))，你输入的是 \(hexCode(password))。不会写入任何字节"
                }
            }
            pairBusy = false
            pendingPairPassword = nil
            return
        }
        previousPairPassword = pumpModelCode
        if let prev = pumpModelCode, prev != password { restorePassword = prev }
        pendingPairPassword = password
        pairCheckAttempts = 0
        paired = false
        pairBusy = true
        session.send(PumpCommands.setDevicePassword(deviceInfo: info, password: password))
        pairStatus = "密码已发出，2 秒后读回校验…"
        scheduleReadBack(after: 2.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
            guard let self, self.pendingPairPassword != nil else { return }
            self.pendingPairPassword = nil
            self.pairBusy = false
            self.paired = false
            self.pairStatus = "9 秒内没有读到校验回包。泵可能没接受这次写入，可重试；不要连续猛点"
        }
    }

    func hexCode(_ value: Int) -> String {
        String(format: "%06X", value)
    }

    /// 清空泵内密码：SET model=0。只有用户显式确认后才调。
    func clearPassword() {
        guard connected, let info = deviceInfo, EntityCodec.deviceInfoValid(info),
              let id = EntityCodec.deviceIdentifier(info), id == lastDeviceID else {
            pairStatus = "没有有效的设备档案，不能清空密码"
            return
        }
        previousPairPassword = pumpModelCode
        pendingPairPassword = 0
        pairCheckAttempts = 0
        pairBusy = true
        paired = false
        session.send(PumpCommands.setDevicePassword(deviceInfo: info, password: 0))
        pairStatus = "已请求清空密码（写 0），2 秒后读回校验…"
        scheduleReadBack(after: 2.0)
    }

    /// 写错了密码就用同一份 20 字节档案把旧值写回去（不猜、不补零）。
    func restorePreviousPassword() {
        guard connected, let info = deviceInfo, EntityCodec.deviceInfoValid(info),
              let prev = restorePassword else {
            pairStatus = "没有可写回的旧密码"
            return
        }
        pendingPairPassword = prev
        pairCheckAttempts = 0
        pairBusy = true
        paired = false
        session.send(PumpCommands.setDevicePassword(deviceInfo: info, password: prev))
        pairStatus = "正在写回旧密码 \(prev)，2 秒后读回…"
        scheduleReadBack(after: 2.0)
    }

    private func scheduleReadBack(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.connected, self.pendingPairPassword != nil else { return }
            self.session.send(PumpCommands.readDevice())
        }
    }

    func scan() {
        devices.removeAll()
        append("开始扫描")
        session.scan()
    }
    func stopScan() { session.stopScan() }
    func reconnect() {
        stateText = "重连中…"
        session.reconnect()
    }
    func connect(_ device: PumpDevice) {
        selectedID = device.id
        deviceName = device.name
        // 换设备/重连时必须丢掉上一台的档案，否则可能把 A 泵的 EntityDevice 写到 B 泵
        deviceInfo = nil
        pumpModelCode = nil
        lastDeviceID = nil
        restorePassword = nil
        previousPairPassword = nil
        needsOverwriteConfirm = false
        pendingPairPassword = nil
        pairBusy = false
        pairStatus = ""
        if let pairedName = pairedDeviceName, pairedName != device.name { paired = false }
        session.connect(device)
    }
    func disconnect() {
        session.disconnect()
        connected = false
    }

    func refreshStatus() {
        guard connected else {
            append("未连接，刷新未发送")
            return
        }
        // 四条 GET 之间留间隔，避免泵端一次收太多命令丢包
        readMode()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.readBasal() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.readSetting() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in self?.readTemp() }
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

    /// 未连接/未配对时的写命令一律拦在这里，避免“界面说发了、其实没发”。
    @discardableResult
    private func canSend(needPair: Bool = false) -> Bool {
        if changeBusy {
            append("换敷贴/退回正在进行，等它结束再发命令")
            return false
        }
        if !connected {
            append("未连接，命令未发送")
            return false
        }
        if needPair && !paired {
            append("未配对，命令未发送")
            return false
        }
        return true
    }

    @discardableResult
    func setRun(_ mode: PumpRunMode) -> Bool {
        guard canSend(needPair: true) else { return false }
        session.send(PumpCommands.setRunMode(mode))
        append("模式 → \(mode)")
        return true
    }

    func setBasal(_ rates: [Double]) {
        guard canSend(needPair: true) else { return }
        session.send(PumpCommands.setBasalProfile(rates))
        append("写入基础率")
    }

    func setTemp(rate: Double, minutes: Int) {
        guard canSend(needPair: true) else { return }
        session.send(PumpCommands.setTemporaryBasal(rate: rate, minutes: minutes))
        append(String(format: "临时基础率 %.2f U/h × %d 分钟", rate, minutes))
    }

    func deliverBolus(total: Double, extended: Double, minutes: Int) {
        guard canSend(needPair: true) else { return }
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
        guard canSend(needPair: true) else { return }
        session.send(PumpCommands.stopBolus())
        append("停止大剂量")
    }

    func prime(units: Double) {
        guard canSend(needPair: true) else { return }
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
           message.operation == .acknowledge
            || (message.operation == .notify
                && message.parameter == DeliveryParameter.rewinding.rawValue) {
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
            guard EntityCodec.deviceInfoValid(message.data) else {
                pairStatus = "泵回包不是有效的 EntityDevice（\(message.data.count)B / ID 全 0 或 FF），已拒绝任何回写"
                return
            }
            deviceInfo = message.data
            let model = Int32(littleEndianData: message.data.subdata(in: 8..<12))
            pumpModelCode = Int(model)
            let version = Int32(littleEndianData: message.data.subdata(in: 12..<16))
            if version > 0 { firmwareVersion = "v\(version)" }
            lastDeviceID = EntityCodec.deviceIdentifier(message.data)
            if pendingPairPassword == nil {
                pairStatus = "读到泵信息，密码位=\(model)"
            } else if let pending = pendingPairPassword {
                if model == pending {
                    pendingPairPassword = nil
                    pairCheckAttempts = 0
                    pairBusy = false
                    paired = true
                    needsOverwriteConfirm = false
                    if let prev = previousPairPassword, prev != model {
                        restorePassword = prev
                    } else {
                        restorePassword = nil
                    }
                    pairedDeviceName = deviceName
                    UserDefaults.standard.set(deviceName, forKey: "pairedDeviceName")
                    pairStatus = "配对成功：泵内密码位已变成 \(model)"
                } else if pairCheckAttempts < 2 {
                    pairCheckAttempts += 1
                    pairStatus = "读回 \(model)，与写入的 \(pending) 不一致，重试 \(pairCheckAttempts)/2…"
                    scheduleReadBack(after: 2.0)
                } else {
                    pendingPairPassword = nil
                    pairBusy = false
                    paired = false
                    pairStatus = "写入没生效：读回 \(model)，期望 \(pending)。泵仍能连接，可重试"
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
    /// 只认「电量位合法(1…100)」的记录，避免把历史事件的 parameter 误当电量/余量。
    private func applyStatus(_ record: HistoryRecord) {
        guard let b = record.batteryPercent else { return }
        batteryPercent = b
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
