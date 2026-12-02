# 微泰贴泵（MTM-1）协议笔记 v2

> 数据源：`羽aps` / `3.4.2.6智慧度aaps` 的 `cn.tking.android.aaps.pumps.equil` + 厂商 SDK `com.microtechmd.library` + `libjni_interface.so`（arm64-v8a，带符号）。
> 本文结论全部来自反汇编 **+ unicorn 模拟执行验证**，不是猜测；未经真机验证的部分会明确标注。

---

## 1. 与 Equil 5.3（B 包）的区别

| | 微泰 MTM-1（本文） | Equil 5.3 / 5.3D |
|---|---|---|
| 驱动 | `cn.tking.android.aaps.pumps.equil`（羽aps） | `app.aaps.pump.equil` |
| 底层 | 厂商 SDK + `libjni_interface.so` | 纯 Kotlin 自研 |
| 加密 | **无**（明文 + 双 CRC） | AES-256-GCM |
| 传输 | BLE `0000F000` / `0000F001` | 同左 |
| 报文 | 12 字节头 + 分片载荷 | port+code+tag+iv+密文 |

两者的 UUID 相同但协议不兼容。

---

## 2. 调用链

```
EquilPumpBLE → PresenterDelivery / PresenterMonitor / PresenterSystem
            → ServiceRemote / TaskRemoteComm（端口=1，队列 + ACK + 重发）
            → PeripheralDevice → PeripheralBLE（GATT 写 F001 / 订阅通知）
            → JNIInterface.send(address, sourcePort, targetPort, mode, operation, parameter, data)
            → TaskComm_Send → 队列 → 写线程 → DevComm_Send → 组帧 → 写出
```

`JNIInterface.send` 的参数名在 smali 的 `MethodParameters` 里可直接读到：
`address, sourcePort, targetPort, mode, operation, parameter, data`。
`TaskRemoteComm.getPort()` 返回 `1`。

---

## 3. 帧格式（已确认）

每个 BLE 包是一帧，**12 字节头 + 数据**：

| 偏移 | 长度 | 字段 | 说明 |
|---|---|---|---|
| 0 | 1 | address | 目标设备地址（本机为泵地址，SDK 里由 `DevComm_Initialize` 的 config[0] 设定） |
| 1 | 1 | port | `TaskComm_Send` 传入，实测为 0 |
| 2 | 1 | length | **整帧长度 = 12 + 本帧数据长度**（不是数据长度本身） |
| 3 | 1 | offset | 本帧数据在整条消息中的偏移，逐帧累加 |
| 4 | 1 | seq | 序号 0..63；**最后一帧置 bit7（0x80）**；另有 bit6(0x40) 标志 |
| 5 | 1 | CRC8 | 对 byte0..byte4 的 CRC-8/MAXIM（poly 0x8C，init 0） |
| 6 | 1 | sourcePort | 源端口 |
| 7 | 1 | targetPort | 目标端口 |
| 8 | 2 | CRC16 | **小端**，对 `byte6..7 + byte10..11 + 数据区` 的 CRC-16/MODBUS（poly 0xA001，init 0xFFFF） |
| 10 | 1 | mode | 0=ACK，1=NO_ACK |
| 11 | 1 | operation | 0=EVENT 1=SET 2=GET 3=WRITE 4=READ 5=NOTIFY 6=ACK |
| 12 | n | data | 载荷，**前两字节 = operation、parameter，其后才是业务数据** |

校验顺序（`DevComm_Send` 实际执行）：

1. 先算 CRC16：`crc = CRC16(byte6..7, init=0xFFFF)` → `crc = CRC16(byte10..11, crc)` → `crc = CRC16(data, crc)`，结果写 byte8..9。
2. 再算 CRC8：`CRC8(byte0..4)` 写 byte5。
3. 数据拷到 byte12 起，长度字段 = 12 + 数据长度。

### 模拟验证记录

用 unicorn 直接执行 `DevComm_Send(addr=0, port=0, srcPort=0x11, dstPort=0x22, data=[AA BB CC DD], len=4, mode=0)`，实际在设备结构里生成：

```
01 00 06 00 00 1C | 11 22 | 42 69 | 00 33 | AA BB CC DD
^  ^  ^  ^  ^  ^     ^  ^    ^  ^    ^  ^
|  |  |  |  |  CRC8  |  |    CRC16  mode op
|  |  |  |  seq      源端口 目标端口
|  |  |  offset
|  |  length（该次因为分片长度参数异常而溢出成 0x06，正常应为 12+n）
|  port
address
```

校验：`CRC8(01 00 06 00 00)=0x1C` ✅；`CRC16(11 22 → 00 33 → AA BB CC DD)=0x6942` ✅（与帧内 `42 69` 一致）。

### 分片

- 单帧上限 `0xFA`（250 字节，含 12 字节头），即每片业务数据最多 238 字节。
- 超过则按 offset 连续切分，seq 递增，末帧 `seq|0x80`。
- 接收端按 `offset` 拼回整条消息，用 `length-12` 取数据长度。

### 尚未确认

1. `address` / `port` 的实际取值（需要真机抓一次连接首帧）。
2. 连接握手（`DevComm_Link` / `TaskComm_SetConfig` 的参数）与心跳 `DevComm_Tick` 周期。
3. ACK 行为：`mode=ACK` 时对端回什么、超时重发参数（在 `TaskRemoteComm` Java 层，后续补）。
4. 业务命令表：每个动作（基础率、大剂量、暂停、读历史）对应的 `sourcePort/targetPort/operation/parameter`，需从 `PresenterDelivery`/`PresenterMonitor` 的调用点逐个提取。

---

## 4. 下一步

1. 从 SDK 的 `Presenter*` 方法里提取「端口 + operation + parameter」命令表（纯静态，可继续做）。
2. 抓一次 BLE 抓包锁定 address/port 与握手帧（10 秒即可）。
3. 输出 Swift 实现（CoreBluetooth）并用工具回放校验帧。

---

## 6. 连接与链路（Java 层可读部分）

- `EntityDevice.setInterface(1)` → BLE（2 才是经典蓝牙）；`setBond(1)` 表示需要绑定。
- `PeripheralDevice.connect()` → `PeripheralBLE.connect(MAC)`；断开时调 `JNIInterface.switchLink(index, 0)` 再 `switchLink(index, 1)`。
- `TaskRemoteComm` 常量：`INTERVAL_CONNECTION_TIMEOUT = 0x2710`（10 秒）、`INTERVAL_LINK_CHECK = 0x64`（100 ms 链路轮询）。
- 消息在 Java 层先 `EntityMessage.toByteArray()` 入队，再由 native 写线程组帧，Java 只管「逻辑消息」。

### 仍需真机确认

1. 连接后是否要先发一条 system 模块（port 0）的 SET 消息做握手。
2. `mode=0`（ACK）与 `mode=1`（NO_ACK）分别对应哪些命令；泵的 ACK 是独立帧还是带 operation=6 的应答。
3. 超时重发次数（Java 层未见显式重试常量，可能由 `MessageList` 的定时器驱动）。

## 锁泵风险与写保护（v0.7.0）

`SET system 0/parameter 0` 是唯一会改写泵身份的命令，payload 就是 20 字节 `EntityDevice`
（6 字节 ID + endian + type + model(密码) + version + capacity）。写错这一帧的代价是泵不再认这台手机，
所以代码里加了几道硬门槛，任何一道不过都不发 SET：

1. **长度必须是 20 字节**。旧实现里 `if data.count < 20 { 补 0 }` 会把 6 字节设备 ID 写成 `00 00 00 00 00 00`，
   这是最典型的“写废”路径，已删除，改成 `precondition`。
2. **ID 不能全 0 / 全 FF**，endian 只能是 0 或 1，model/version/capacity 不能为负；不满足就不认为读到了 `EntityDevice`。
3. **ID 必须等于本次连接读回的那台泵**（`lastDeviceID`），防止把 A 泵的档案写到 B 泵。
4. **设备名不是 `EQ` 开头时阻断**，需要用户显式确认“这是 MTM-1 贴敷泵”。
5. **泵内已有密码（model != 0）且新值不同时阻断**，需要显式勾选覆盖 —— 否则原密码失效、原控制器也进不去。
6. **写完必须读回校验**：2 秒后自动 `GET system 0/0`，`model == 期望值` 才置 `paired = true`；
   不一致重试 2 次，仍不一致则报“写入未生效”，9 秒无回包也会结束等待。界面不会在没确认前说“已配对”。

其余写命令（setMode / basal / temp / bolus / priming / rewinding）统一在 `canSend()` 里拦：
未连接、未配对直接拒绝并写日志，不会出现“界面说发了、实际没发”。
刷新状态的四条 GET 改成 0.25 秒间隔，避免泵端一次收太多命令。

## 第二轮排查（v0.7.2）

- **换泵串档**：`connect()` 现在清空 `deviceInfo / pumpModelCode / lastDeviceID / restorePassword`，
  并把覆盖类开关复位；否则重连到另一台泵时，`pair()` 的 ID 校验会拿上一台的档案“自洽通过”，
  把 A 泵的 20 字节写到 B 泵。这是最容易锁泵的一条，已堵。
- **连上自动读档案**：`.ready` 后 0.4 秒发一次 `GET system 0/0`；之前 `readDeviceInfo()` 没有任何 UI 入口，
  导致 `deviceInfo` 永远为空、配对必然被拦。密码页另加「重新读取泵信息」按钮。
- **写回旧密码提前可用**：发送 SET 前就记住旧值，读回超时/失败也能点「写回旧密码」。
- **完成条件收紧**：换敷贴的 `finishTracked` 只认 ACK，或 `parameter == rewinding` 的 NOTIFY；
  以前任何 delivery 端口 notify 都会误判“推杆已退到底”。
- **命令互斥**：`changeBusy` 期间所有写命令拒绝，避免退回过程中插入 setMode/basal。
- **排气冷却**：换敷贴排气按钮 1.5 秒冷却，避免连点堆叠多次推注。
- **重组加固**：多帧重组检查 source/target 端口一致性；收到 CRC 不符的帧不再静默接受，写进调试日志（但不丢弃，防止泵端 CRC 覆盖范围与本地假设不同时变成“聋子”）。
- **状态解析收紧**：电量必须是 1…100 才认，余量跟着这条记录走，避免把历史事件参数当电量。
- **密码输入**：只接受 0-9/A-F，界面显示“HEX = 十进制”，防止把 0x12 当 12 写错。
- **推杆退回**：换敷贴第一步加了确认弹窗，明确“会真的驱动推杆”。

## 连接阶段排查（v0.7.3）

现象：配对第 3 步显示「未连接」、`泵内密码位 -`、按钮全灰。

代码层发现三件事：

1. **服务发现写死成 `discoverServices([F000])`**。只要固件用的是别的 Service UUID（或 F000 的 128 位变体），
   iOS 就回空数组，界面报“没有发现 F000 服务”。现在改成 `discoverServices(nil)` 拿全量服务，
   优先找 F001；找不到再退到“任意可写特征”，并把真实 UUID 全部写进日志。
2. **扫描步点一下设备就直接跳第 3 步**，连接还在进行/已掉线时用户只看到“未连接”。
   现在点设备只发起连接，行尾显示“连接中/已连接/点一下重连”，必须真的 `ready` 才能进第 3 步。
3. **没有超时与重连**。加了 15 秒连接看门狗、`reconnect()`（用缓存的 peripheral，扫描列表被清空也能重连）、
   断开时给出具体原因而不是静默回 idle。

另外把连接日志（广播、服务、特征、断开原因）直接放进配对页，可展开查看。
提示也写清：泵同时只接受一台中心设备，原控制器/AAPS 还连着时 iOS 必然连不上或连上即掉。

## 配对密码的长度与进制（v0.7.5）

羽包的配对码是 **6 位**。`PwdUtils.decode` 的算法按每位字符左移 4 位累加，等价于把字符串当十六进制解释：

```kotlin
var result = 0
for (c in pwd) { result = (result shl 4) or Integer.parseInt(c.toString()) }
```

所以 `123456` → `0x123456` = 1193046。这是 AAPS 的默认口径，只有当泵的 model 是 AAPS 自己写入时才自洽。

但对“原厂控制器设过密码”的泵，model 很可能就是十进制 123456。因此 UI 提供两种口径：

- **十进制（默认）**：`123456` → 123456（0x01E240），符合“输什么就是什么”
- **十六进制（AAPS 兼容）**：`123456` → 0x123456

判断方法：连上读 `EntityDevice`，界面会把泵内 model 同时显示成 `1193046（0x123456）`。
拿控制器上显示的 6 位数对比，哪种写法对得上就用哪种。

安全约束不变：泵内 model≠0 时只校验、不写入；只有 model==0 才写；清空需要单独红色按钮确认。


## 来源清单（v0.7.6 记录）

- 帧头/CRC/端口/参数码/实体编码/密码 hex 解码/电量-余量解码：羽包（`com.microtechmd.library` + equil 驱动）
- 推杆退回 200U：羽包 `doDressing` 的 `rewind(0x30D40)`，不是 5.3D
- BLE 传输层：iOS CoreBluetooth 自写（Android 的蓝牙栈无法移植）
- UI/向导：你的 `equil-controller`
- 写保护/读回校验/确认弹窗：我们加的，羽包没有
- 6 位长度与十进制模式：羽包的 `PwdUtils` 只做 hex 解码、不限制位数；6 位来自你的说明，十进制选项是我们加的
