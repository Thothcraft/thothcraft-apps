@preconcurrency import CoreBluetooth
import Foundation

/// Thoth watch auto-connect — discovers the PineTime/InfiniTime fork
/// (`thothcraft-watch-<mac tail>`, legacy `thothWatch` / `InfiniTime`) and owns
/// the single BLE link whenever the watch is advertising.
///
/// The watch has a single-slot NimBLE link: while a phone holds it the watch
/// either stops advertising or rejects the connection, so "connect when free"
/// is simply "connect when it advertises" — retry on failure covers the phone
/// just-disconnected window.
///
/// GATT surface (docs/ble-contract.md):
///   IMU service `32403790-0000-1000-7450-bf445e5829a2`, notify `32403791-…`
///   DIS 2a26 firmware rev, BAS 2a19 battery level — both read once on connect.
@MainActor
final class ThothWatchService: NSObject, ObservableObject {
  static let shared = ThothWatchService()

  enum State: Equatable {
    case off
    case scanning
    case connecting(name: String)
    case connected(name: String)
    case busy(name: String)  // watch refused the link — likely held by a phone
  }

  @Published private(set) var state: State = .off
  @Published private(set) var firmware: String?
  @Published private(set) var battery: Int?
  @Published private(set) var imuPackets = 0
  @Published private(set) var enabled = false

  var isConnected: Bool {
    if case .connected = state { return true }
    return false
  }

  var watchName: String? {
    switch state {
    case .connecting(let name), .connected(let name), .busy(let name): return name
    default: return nil
    }
  }

  /// Short status for the fleet bar ("linked", "searching", "held by phone").
  var detailLabel: String {
    switch state {
    case .off: return "link off"
    case .scanning: return "searching"
    case .connecting: return "connecting"
    case .connected:
      var bits: [String] = []
      if let battery { bits.append("\(battery)%") }
      if let firmware { bits.append("fw \(firmware)") }
      return bits.isEmpty ? "linked" : bits.joined(separator: " · ")
    case .busy: return "held by phone"
    }
  }

  private nonisolated static let imuService = CBUUID(string: "32403790-0000-1000-7450-bf445e5829a2")
  private nonisolated static let imuChar = CBUUID(string: "32403791-0000-1000-7450-bf445e5829a2")
  private nonisolated static let disService = CBUUID(string: "180A")
  private nonisolated static let fwRevChar = CBUUID(string: "2A26")
  private nonisolated static let basService = CBUUID(string: "180F")
  private nonisolated static let batteryChar = CBUUID(string: "2A19")
  private nonisolated static let namePrefixes = ["thothcraft-watch", "thothWatch", "InfiniTime", "Pinetime"]

  private var central: CBCentralManager!
  private var peripheral: CBPeripheral?
  private var retryWork: DispatchWorkItem?

  private override init() {
    super.init()
    central = CBCentralManager(delegate: self, queue: .main)
  }

  func setEnabled(_ on: Bool) {
    enabled = on
    if !on {
      if central.isScanning { central.stopScan() }
      retryWork?.cancel()
      if let peripheral { central.cancelPeripheralConnection(peripheral) }
      self.peripheral = nil
      state = .off
      return
    }
    beginScanIfPossible()
  }

  private func beginScanIfPossible() {
    guard enabled, central.state == .poweredOn, peripheral == nil else { return }
    // Scan unfiltered: the IMU service is in the contract but the currently
    // flashed firmware may only put the name in the advert. Name-prefix match
    // in didDiscover covers both.
    if !central.isScanning {
      central.scanForPeripherals(
        withServices: nil,
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }
    state = .scanning
  }

  private func scheduleRetry() {
    retryWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.enabled else { return }
      self.beginScanIfPossible()
    }
    retryWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
  }
}

extension ThothWatchService: CBCentralManagerDelegate {
  nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
    Task { @MainActor in
      switch central.state {
      case .poweredOn:
        beginScanIfPossible()
      default:
        state = .off
      }
    }
  }

  nonisolated func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi: NSNumber
  ) {
    // Extract the Sendable facts on the delegate queue before hopping actors.
    let name =
      (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
    let serviceHit =
      ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
      .contains(Self.imuService)
    let nameHit = Self.namePrefixes.contains { name.hasPrefix($0) }
    guard nameHit || serviceHit else { return }
    let display = name.isEmpty ? "thoth watch" : name

    Task { @MainActor in
      guard enabled, self.peripheral == nil else { return }
      self.peripheral = peripheral
      state = .connecting(name: display)
      peripheral.delegate = self
      central.connect(peripheral, options: nil)
    }
  }

  nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    Task { @MainActor in
      guard enabled, peripheral == self.peripheral else {
        central.cancelPeripheralConnection(peripheral)
        return
      }
      state = .connected(name: watchName ?? "thoth watch")
      peripheral.discoverServices([Self.imuService, Self.disService, Self.basService])
      // Connected: keep scanning stopped — the link slot is ours now.
      central.stopScan()
    }
  }

  nonisolated func centralManager(
    _ central: CBCentralManager,
    didFailToConnect peripheral: CBPeripheral,
    error: Error?
  ) {
    Task { @MainActor in
      state = .busy(name: watchName ?? "thoth watch")
      self.peripheral = nil
      // The watch refused — most likely a phone is holding its single link.
      // Keep polling gently; when the phone lets go the next attempt lands.
      scheduleRetry()
    }
  }

  nonisolated func centralManager(
    _ central: CBCentralManager,
    didDisconnectPeripheral peripheral: CBPeripheral,
    error: Error?
  ) {
    Task { @MainActor in
      self.peripheral = nil
      firmware = nil
      battery = nil
      imuPackets = 0
      if enabled { beginScanIfPossible() }
    }
  }
}

extension ThothWatchService: CBPeripheralDelegate {
  nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    Task { @MainActor in
      guard let services = peripheral.services else { return }
      for service in services {
        switch service.uuid {
        case Self.imuService:
          peripheral.discoverCharacteristics([Self.imuChar], for: service)
        case Self.disService:
          peripheral.discoverCharacteristics([Self.fwRevChar], for: service)
        case Self.basService:
          peripheral.discoverCharacteristics([Self.batteryChar], for: service)
        default:
          break
        }
      }
    }
  }

  nonisolated func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    Task { @MainActor in
      guard let chars = service.characteristics else { return }
      for char in chars {
        switch char.uuid {
        case Self.imuChar:
          peripheral.setNotifyValue(true, for: char)
        case Self.fwRevChar, Self.batteryChar:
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
      case Self.fwRevChar:
        firmware = String(data: data, encoding: .utf8)?
          .trimmingCharacters(in: .controlCharacters)
      case Self.batteryChar:
        battery = data.first.map(Int.init)
      case Self.imuChar:
        imuPackets += 1
      default:
        break
      }
    }
  }
}
