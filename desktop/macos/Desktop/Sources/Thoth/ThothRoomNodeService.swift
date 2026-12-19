@preconcurrency import CoreBluetooth
import Foundation

/// Thoth room-node discovery + commissioning — the app-side client for
/// sense nodes (`thothcraft-room1-<id6>`, unprovisioned `thoth-setup-*`).
///
/// Mirrors the watch service's roles but stays a *browser*, not a
/// permanent link holder: room nodes are owned by the user, commissioned
/// once, then consumed over their LAN API (`http://<ip>:5000/api/*`).
/// The BLE link is opened only while commissioning a node.
///
/// GATT surface (thothcraft-iot/docs/ble-contract.md):
///   a0630100 Wi-Fi commissioning service
///   a0630101 CONFIGURE (write {ssid,psk[,node]} — {forget:true} resets)
///   a0630102 STATUS (read+notify: unprovisioned|provisioning|online|failed:*)
///   a0630104 DEVICE_ID (read)
///   a0630105 NODE_INFO (read → {ip,port,...} LAN API)
@MainActor
final class ThothRoomNodeService: NSObject, ObservableObject {
  static let shared = ThothRoomNodeService()

  struct Node: Identifiable, Equatable {
    let id: String  // CBPeripheral identifier
    var name: String
    var rssi: Int
    var lastSeen: Date
    var unprovisioned: Bool
  }

  enum LinkState: Equatable {
    case idle
    case connecting
    case connected
    case provisioning
    case online
    case failed(String)
  }

  @Published private(set) var nodes: [Node] = []
  @Published private(set) var activeName: String?
  @Published private(set) var link: LinkState = .idle
  @Published private(set) var deviceId: String?
  @Published private(set) var nodeInfo: [String: Any]?
  @Published private(set) var enabled = true

  /// LAN API root once NODE_INFO answers — where raw/predictions are read.
  var apiBase: String? {
    guard let info = nodeInfo,
          let ip = info["ip"] as? String, !ip.isEmpty else { return nil }
    let port = (info["port"] as? Int) ?? 5000
    return "http://\(ip):\(port)"
  }

  /// Fleet-bar label mirroring the watch pill.
  var detailLabel: String {
    if case .online = link { return "room online" }
    if case .provisioning = link { return "joining Wi-Fi" }
    if case .connecting = link { return "linking" }
    if case .connected = link { return "linked" }
    if case .failed(let why) = link { return why }
    switch nodes.count {
    case 0: return "searching"
    case 1: return nodes[0].name
    default: return "\(nodes.count) rooms"
    }
  }

  private nonisolated static let svcUUID = CBUUID(
    string: "a0630100-01c4-4d1e-9b2f-0011778899aa")
  private nonisolated static let charConfigure = CBUUID(
    string: "a0630101-01c4-4d1e-9b2f-0011778899aa")
  private nonisolated static let charStatus = CBUUID(
    string: "a0630102-01c4-4d1e-9b2f-0011778899aa")
  private nonisolated static let charDeviceId = CBUUID(
    string: "a0630104-01c4-4d1e-9b2f-0011778899aa")
  private nonisolated static let charNodeInfo = CBUUID(
    string: "a0630105-01c4-4d1e-9b2f-0011778899aa")
  private nonisolated static let namePrefixes = [
    "thothcraft-room", "thoth-setup-", "thoth-node", "room-node", "room1",
  ]
  private nonisolated static let seenTTL: TimeInterval = 45

  /// Created lazily on first enable — a manager instantiated during app
  /// startup can stall in `.unknown` forever (session attaches but the state
  /// callback never delivers). Mirrors BluetoothManager's lazy pattern.
  private lazy var central: CBCentralManager = {
    CBCentralManager(delegate: self, queue: .main)
  }()
  private var centralPollTask: Task<Void, Never>?
  private var peripheral: CBPeripheral?
  private var configureChar: CBCharacteristic?
  private var statusChar: CBCharacteristic?
  private var nodeInfoChar: CBCharacteristic?

  private override init() {
    super.init()
  }

  func setEnabled(_ on: Bool) {
    enabled = on
    if !on {
      if let peripheral { central.cancelPeripheralConnection(peripheral) }
      self.peripheral = nil
      nodes = []
      link = .idle
      return
    }
    // Poll instead of trusting centralManagerDidUpdateState — quiet launches
    // don't reliably deliver it, and scan attempts while poweredOn are cheap.
    centralPollTask?.cancel()
    centralPollTask = Task { [weak self] in
      for i in 0..<40 {
        try? await Task.sleep(for: .seconds(3))
        guard let self, !Task.isCancelled else { return }
        self.beginScanIfPossible()
        if self.central.isScanning { return }
        // state is a cached delegate value — it can read .unknown while the
        // radio is actually up. Probe a raw scan once; didDiscover still fires.
        if i == 5, !self.central.isScanning {
          log("ThothRoomNodeService: probing scan despite state=\(self.central.state.rawValue)")
          self.central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
      }
    }
    beginScanIfPossible()
  }

  /// Commission `peripheral` onto Wi-Fi — writes {ssid,psk} to a0630101.
  /// The node pushes STATUS notifications; provisioning completes when it
  /// reports "online" (or a "failed:*" reason we surface).
  func provision(ssid: String, psk: String, name: String? = nil) {
    guard let configureChar else { return }
    var payload: [String: Any] = ["ssid": ssid, "psk": psk]
    if let name, !name.isEmpty {
      payload["name"] = name
    }
    if let data = try? JSONSerialization.data(withJSONObject: payload) {
      peripheral?.writeValue(data, for: configureChar, type: .withResponse)
      link = .provisioning
    }
  }

  /// Drop saved creds on the node — returns it to the unprovisioned beacon.
  func forget() {
    guard let configureChar else { return }
    if let data = try? JSONSerialization.data(withJSONObject: ["forget": true]) {
      peripheral?.writeValue(data, for: configureChar, type: .withResponse)
    }
  }

  /// Open the commissioning link to a discovered node.
  func connect(to node: Node) {
    guard let peripheral = discoveredPeripherals[node.id] else { return }
    self.peripheral = peripheral
    activeName = node.name
    link = .connecting
    peripheral.delegate = self
    central.connect(peripheral, options: nil)
  }

  func disconnect() {
    if let peripheral { central.cancelPeripheralConnection(peripheral) }
    peripheral = nil
    link = .idle
    activeName = nil
  }

  private var discoveredPeripherals: [String: CBPeripheral] = [:]

  private func beginScanIfPossible() {
    guard enabled, central.state == .poweredOn, peripheral == nil else {
      log(
        "ThothRoomNodeService: scan skipped enabled=\(enabled) state=\(central.state.rawValue) peripheral=\(peripheral != nil)")
      return
    }
    if !central.isScanning {
      central.scanForPeripherals(
        withServices: nil,
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
      log("ThothRoomNodeService: scanning for room nodes")
    }
  }
}

extension ThothRoomNodeService: CBCentralManagerDelegate {
  nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
    Task { @MainActor in
      log("ThothRoomNodeService: central state \(central.state.rawValue)")
      if central.state == .poweredOn { beginScanIfPossible() }
      else { nodes = []; link = .idle }
    }
  }

  nonisolated func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi: NSNumber
  ) {
    let name =
      (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
      ?? peripheral.name ?? ""
    let serviceHit =
      ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
      .contains(Self.svcUUID)
    let nameHit = Self.namePrefixes.contains {
      name.lowercased().hasPrefix($0)
    }
    guard nameHit || serviceHit else { return }
    let id = peripheral.identifier.uuidString
    let rssiInt = rssi.intValue
    let unprovisioned = name.lowercased().hasPrefix("thoth-setup-")

    Task { @MainActor in
      discoveredPeripherals[id] = peripheral
      let now = Date()
      if let idx = nodes.firstIndex(where: { $0.id == id }) {
        nodes[idx].name = name.isEmpty ? nodes[idx].name : name
        nodes[idx].rssi = rssiInt
        nodes[idx].lastSeen = now
        nodes[idx].unprovisioned = unprovisioned
      } else {
        let display = name.isEmpty ? "room node" : name
        nodes.append(Node(
          id: id, name: display,
          rssi: rssiInt, lastSeen: now, unprovisioned: unprovisioned))
        log(
          "ThothRoomNodeService: discovered \(display) rssi=\(rssiInt) unprovisioned=\(unprovisioned)")
      }
      nodes.removeAll { now.timeIntervalSince($0.lastSeen) > Self.seenTTL }
      nodes.sort { $0.name < $1.name }
    }
  }

  nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    Task { @MainActor in
      link = .connected
      peripheral.discoverServices([Self.svcUUID])
      central.stopScan()
    }
  }

  nonisolated func centralManager(
    _ central: CBCentralManager,
    didFailToConnect peripheral: CBPeripheral,
    error: Error?
  ) {
    Task { @MainActor in
      link = .failed("link failed")
      self.peripheral = nil
      beginScanIfPossible()
    }
  }

  nonisolated func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    error: Error?
  ) {
    Task { @MainActor in
      self.peripheral = nil
      configureChar = nil
      statusChar = nil
      if link != .failed("") { link = .idle }
      if enabled { beginScanIfPossible() }
    }
  }
}

extension ThothRoomNodeService: CBPeripheralDelegate {
  nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    Task { @MainActor in
      guard let service = peripheral.services?
        .first(where: { $0.uuid == Self.svcUUID }) else { return }
      peripheral.discoverCharacteristics(
        [Self.charConfigure, Self.charStatus, Self.charDeviceId,
         Self.charNodeInfo], for: service)
    }
  }

  nonisolated func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    Task { @MainActor in
      for char in service.characteristics ?? [] {
        switch char.uuid {
        case Self.charConfigure:
          configureChar = char
        case Self.charStatus:
          statusChar = char
          peripheral.setNotifyValue(true, for: char)
          peripheral.readValue(for: char)
        case Self.charNodeInfo:
          nodeInfoChar = char
          peripheral.readValue(for: char)
        case Self.charDeviceId:
          peripheral.readValue(for: char)
        default:
          break
        }
      }
    }
  }

  nonisolated func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    Task { @MainActor in
      guard error == nil, let data = characteristic.value else { return }
      switch characteristic.uuid {
      case Self.charDeviceId:
        deviceId = String(data: data, encoding: .utf8)?
          .trimmingCharacters(in: .controlCharacters)
      case Self.charNodeInfo:
        nodeInfo = (try? JSONSerialization.jsonObject(with: data))
          as? [String: Any]
      case Self.charStatus:
        handleStatus(data)
      default:
        break
      }
    }
  }

  private func handleStatus(_ data: Data) {
    guard let obj = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any],
          let state = obj["state"] as? String else { return }
    switch state {
    case "online":
      link = .online
      if let peripheral, let nodeInfoChar {
        peripheral.readValue(for: nodeInfoChar)
      }
    case "provisioning":
      link = .provisioning
    case let s where s.hasPrefix("failed"):
      let reason = (obj["reason"] as? String) ?? s
      link = .failed(reason)
    case "unprovisioned", "idle":
      if link == .idle || link == .connected { break }
      link = .connected
    default:
      break
    }
  }
}
