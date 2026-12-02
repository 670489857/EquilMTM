import CoreBluetooth
import Foundation

/// 扫描到的设备
public struct PumpDevice: Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var rssi: Int
    public var serviceUUIDs: [String]

    /// 泵的广播名以 EQ 开头（EQUIL…）；这是主过滤条件
    public var isEquilNamed: Bool { name.uppercased().hasPrefix("EQ") }

    /// 放宽的候选（EQ 之外的厂商关键字），只用于排序与提示
    public var looksLikePump: Bool {
        if isEquilNamed { return true }
        let n = name.uppercased()
        return n.contains("MTM") || n.contains("MICROTECH")
            || n.contains("WEITAI") || n.contains("微泰")
    }
}

/// 微泰泵 BLE 通道：Service F000 / Characteristic F001
public final class PumpBLE: NSObject {
    public static let serviceUUID = CBUUID(string: "0000F000-0000-1000-8000-00805F9B34FB")
    public static let characteristicUUID = CBUUID(string: "0000F001-0000-1000-8000-00805F9B34FB")

    public enum State {
        case idle
        case bluetoothOff
        case scanning
        case connecting
        case ready
        case failed(String)
    }

    public var onStateChange: ((State) -> Void)?
    public var onDevices: (([PumpDevice]) -> Void)?
    public var onReceive: ((Data) -> Void)?
    /// 原始诊断行：中央状态、扫描调用、每条广播、连接握手，全部原样吐出
    public var onDebug: ((String) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withoutResponse

    private var found: [UUID: (peripheral: CBPeripheral, device: PumpDevice)] = [:]
    private var lastPublish = Date.distantPast
    private var pendingScan = false
    private var scanTimer: Timer?
    private var connectTimer: Timer?
    private var currentDevice: PumpDevice?
    private var currentPeripheral: CBPeripheral?
    private var pendingServiceCount = 0
    private var bestFallbackCharacteristic: CBCharacteristic?

    public override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
        debug("init CBCentralManager, state=\(Self.describe(central.state))")
    }

    static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "poweredOn(5)"
        case .poweredOff: return "poweredOff(4)"
        case .unauthorized: return "unauthorized(3)"
        case .unsupported: return "unsupported(2)"
        case .resetting: return "resetting(1)"
        case .unknown: return "unknown(0)"
        @unknown default: return "other(\(state.rawValue))"
        }
    }

    private func debug(_ line: String) { onDebug?(line) }

    /// 不过滤 service：泵的广播包里不一定带 F000，靠名字和用户选择
    public func startScan() {
        debug("startScan() 调用, 当前 CB 状态=\(Self.describe(central.state))")
        guard central.state == .poweredOn else {
            pendingScan = true
            debug("扫描被拦下：CB 状态不是 poweredOn")
            onStateChange?(central.state == .unauthorized ? .failed("蓝牙权限被拒绝") : .bluetoothOff)
            return
        }
        pendingScan = false
        found.removeAll()
        publishDevices(force: true)
        onStateChange?(.scanning)
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        debug("已调用 scanForPeripherals(withServices: nil, allowDuplicates: true)")
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.stopScan()
        }
    }

    public func stopScan() {
        debug("stopScan() 调用")
        scanTimer?.invalidate()
        scanTimer = nil
        central.stopScan()
        if central.state == .poweredOn { onStateChange?(.idle) }
    }

    public func connect(_ device: PumpDevice) {
        guard let entry = found[device.id] else {
            onStateChange?(.failed("设备已失效，请重新扫描"))
            return
        }
        debug("connect -> \(device.name) (\(device.id.uuidString))")
        currentDevice = device
        currentPeripheral = entry.peripheral
        stopScan()
        connectTimer?.invalidate()
        connectTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            guard let self, self.characteristic == nil else { return }
            self.onStateChange?(.failed("连接超时：15 秒内没拿到可写特征"))
            self.debug("connect timeout")
            self.central.cancelPeripheralConnection(entry.peripheral)
        }
        bestFallbackCharacteristic = nil
        self.peripheral = entry.peripheral
        entry.peripheral.delegate = self
        onStateChange?(.connecting)
        central.connect(entry.peripheral, options: nil)
    }

    public func disconnect() {
        connectTimer?.invalidate(); connectTimer = nil
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        characteristic = nil
        peripheral = nil
        currentDevice = nil
        onStateChange?(.idle)
    }

    /// 重连刚才选的那台（握手失败或掉线时用）
    public func reconnect() {
        guard let device = currentDevice else {
            onStateChange?(.failed("没有可重连的设备，请重新扫描"))
            return
        }
        if found[device.id] != nil {
            connect(device)
            return
        }
        guard let peripheral = currentPeripheral else {
            onStateChange?(.failed("设备引用已失效，回第 2 步重新扫描"))
            return
        }
        debug("reconnect 用缓存 peripheral -> \(device.name)")
        characteristic = nil
        bestFallbackCharacteristic = nil
        peripheral.delegate = self
        onStateChange?(.connecting)
        central.connect(peripheral, options: nil)
        connectTimer?.invalidate()
        connectTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            guard let self, self.characteristic == nil else { return }
            self.onStateChange?(.failed("连接超时：15 秒内没拿到可写特征"))
            self.central.cancelPeripheralConnection(peripheral)
        }
    }

    public var selectedDevice: PumpDevice? { currentDevice }

    /// 按帧逐包写入；若特征只支持 write-with-response 则逐包等待回调（由上层节流）
    public func write(_ frame: Data) {
        guard let peripheral, let characteristic else { return }
        peripheral.writeValue(frame, for: characteristic, type: writeType)
    }

    private func publishDevices(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.8 else { return }
        lastPublish = now
        let list = found.values
            .map(\.device)
            .sorted { a, b in
                if a.looksLikePump != b.looksLikePump { return a.looksLikePump }
                return a.rssi > b.rssi
            }
        onDevices?(list)
    }
}

public enum BLEError: Error {
    case bluetoothUnavailable
    case characteristicNotFound
    case notConnected
}

extension PumpBLE: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        debug("centralManagerDidUpdateState -> \(Self.describe(central.state))")
        switch central.state {
        case .poweredOn:
            onStateChange?(.idle)
            if pendingScan { startScan() }
        case .unauthorized:
            onStateChange?(.failed("蓝牙权限被拒绝，去设置里打开"))
        case .poweredOff:
            onStateChange?(.bluetoothOff)
        default:
            break
        }
    }

    public func centralManager(_ central: CBCentralManager,
                               didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any],
                               rssi RSSI: NSNumber) {
        let name = peripheral.name
            ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ?? "未命名设备"
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map(\.uuidString) ?? []
        let advKeys = advertisementData.keys.sorted().joined(separator: ",")
        debug("广播 name=\(name) rssi=\(RSSI.intValue) services=\(services.joined(separator: "|")) keys=[\(advKeys)]")
        let device = PumpDevice(id: peripheral.identifier, name: name,
                                rssi: RSSI.intValue, serviceUUIDs: services)
        found[peripheral.identifier] = (peripheral, device)
        publishDevices()
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        // 不再按 F000 过滤：不同固件/贴牌可能换 UUID，先拿全量再挑
        debug("didConnect，开始发现全部服务")
        peripheral.discoverServices(nil)
    }

    public func centralManager(_ central: CBCentralManager,
                               didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectTimer?.invalidate(); connectTimer = nil
        onStateChange?(.failed("连接失败：\(error?.localizedDescription ?? "未知原因")"))
    }

    public func centralManager(_ central: CBCentralManager,
                               didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connectTimer?.invalidate(); connectTimer = nil
        characteristic = nil
        debug("didDisconnect err=\(error?.localizedDescription ?? "none")")
        onStateChange?(.failed("连接被断开：\(error?.localizedDescription ?? "泵主动断开或超出范围")"))
    }
}

extension PumpBLE: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        debug("didDiscoverServices -> \(peripheral.services?.map { $0.uuid.uuidString }.joined(separator: ",") ?? "nil") err=\(error?.localizedDescription ?? "none")")
        guard let services = peripheral.services, !services.isEmpty else {
            onStateChange?(.failed("这台设备没有暴露任何 GATT 服务（可能不是 BLE 泵）"))
            return
        }
        pendingServiceCount = services.count
        bestFallbackCharacteristic = nil
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { debug("chars error \(service.uuid.uuidString): \(error.localizedDescription)") }
        pendingServiceCount = max(0, pendingServiceCount - 1)
        let chars = service.characteristics ?? []
        debug("service \(service.uuid.uuidString) chars=\(chars.map { $0.uuid.uuidString }.joined(separator: ","))")

        if characteristic == nil {
            // 1) 精确 F001
            if let exact = chars.first(where: { $0.uuid == Self.characteristicUUID }) {
                adopt(exact, on: peripheral)
            } else if let writable = chars.first(where: {
                $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
            }) {
                // 2) 任意可写特征先记下，全部服务扫完再决定
                if bestFallbackCharacteristic == nil {
                    bestFallbackCharacteristic = writable
                } else if let best = bestFallbackCharacteristic,
                          writable.properties.contains(.notify) && !best.properties.contains(.notify) {
                    bestFallbackCharacteristic = writable
                }
            }
        }

        if pendingServiceCount == 0, characteristic == nil, let fallback = bestFallbackCharacteristic {
            adopt(fallback, on: peripheral)
        } else if pendingServiceCount == 0, characteristic == nil {
            onStateChange?(.failed("所有服务里都没有可写特征，确认这是微泰 BLE 泵"))
        }
    }

    private func adopt(_ ch: CBCharacteristic, on peripheral: CBPeripheral) {
        guard characteristic == nil else { return }
        connectTimer?.invalidate(); connectTimer = nil
        characteristic = ch
        writeType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        debug("选中特征 \(ch.uuid.uuidString) write=\(writeType == .withResponse ? "resp" : "noResp") notify=\(ch.properties.contains(.notify))")
        if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
            peripheral.setNotifyValue(true, for: ch)
        }
        onStateChange?(.ready)
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        onReceive?(data)
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: Error?) {
        if let error {
            onStateChange?(.failed("订阅通知失败：\(error.localizedDescription)"))
        }
    }
}
