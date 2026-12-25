import Combine
@preconcurrency import CoreBluetooth
import Foundation
import os.log

/// Fleet presence for the Edge window: which Thothcraft devices are online
/// right now. Mirrors app/lib/thoth/fleet.dart roles.
enum EdgeFleetRole: String, CaseIterable {
  case brain, room, necklace, watch, earbuds

  var label: String {
    switch self {
    case .brain: return "Edge Brain"
    case .room: return "Room Node"
    case .necklace: return "Necklace"
    case .watch: return "Watch"
    case .earbuds: return "Earbuds"
    }
  }

  var icon: String {
    switch self {
    case .brain: return "cpu"
    case .room: return "sensor.tag.radiowaves.forward"
    case .necklace: return "circle.hexagongrid.circle"
    case .watch: return "applewatch"
    case .earbuds: return "earbuds"
    }
  }
}

enum EdgeFleetLink {
  case connected, nearby, seen(Date), offline
}

struct EdgeFleetMember: Identifiable {
  let role: EdgeFleetRole
  let link: EdgeFleetLink
  var detail: String? = nil
  var id: String { role.rawValue }

  var isOnline: Bool {
    switch link {
    case .connected, .nearby: return true
    case .seen(let when): return Date().timeIntervalSince(when) < 300
    case .offline: return false
    }
  }
}

/// Scans BLE for fleet wearables, keeps the pendant's audio path alive and
/// pipes decoded audio through Edge transcribe into timeline observations.
@MainActor
final class EdgeFleetBridge: ObservableObject {
  @Published private(set) var bleState: CBManagerState = .unknown
  @Published private(set) var discovered: [BtDevice] = []
  @Published private(set) var necklace: BtDevice?
  @Published private(set) var necklaceStreaming = false
  @Published private(set) var necklaceCodecSupported = true
  @Published private(set) var lastTranscript: String?

  @Published private(set) var hostWatch = UserDefaults.standard.bool(forKey: "thoth.hostWatch")
  @Published private(set) var hostNecklace = UserDefaults.standard.bool(forKey: "thoth.hostNecklace")

  func setHostWatch(_ on: Bool) {
    hostWatch = on
    UserDefaults.standard.set(on, forKey: "thoth.hostWatch")
    ThothWatchService.shared.setEnabled(on)
  }

  func setHostNecklace(_ on: Bool) {
    hostNecklace = on
    UserDefaults.standard.set(on, forKey: "thoth.hostNecklace")
    if on { pickNecklace(from: discovered) } else { releasePendant() }
  }

  private func releasePendant() {
    sessionGeneration &+= 1
    linkTask?.cancel()
    linkTask = nil
    necklace = nil
    necklaceStreaming = false
    if let current = connection {
      connection = nil
      Task { await current.disconnect() }
    }
  }

  private let logger = Logger(subsystem: "me.omi.desktop", category: "EdgeFleetBridge")
  private let manager = BluetoothManager.shared
  private var scanTask: Task<Void, Never>?
  private var linkTask: Task<Void, Never>?
  private var cancellables = Set<AnyCancellable>()
  private var connection: DeviceConnection?
  private var sessionGeneration: UInt64 = 0

  /// device name -> last observation time, fed from each timeline refresh.
  private var lastSeen: [String: Date] = [:]

  func start() {
    guard scanTask == nil else { return }
    manager.prepareForStateUpdates()
    manager.$bluetoothState.assign(to: &$bleState)
    manager.$discoveredDevices
      .sink { [weak self] devices in
        self?.discovered = devices
        self?.pickNecklace(from: devices)
      }
      .store(in: &cancellables)
    scanTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        self.manager.startScanning(timeout: 6)
        try? await Task.sleep(for: .seconds(30))
      }
    }
    // Phone is the default host. A reconnect or app update must not move
    // capture to another device without a deliberate choice.
    ThothWatchService.shared.setEnabled(hostWatch)
    // Same lifecycle for room nodes: discover thothcraft-room*/thoth-setup-*
    // beacons for app-side commissioning (per docs/ble-contract.md the app,
    // not the brain, is the room node's client).
    ThothRoomNodeService.shared.setEnabled(true)
  }

  func stop() {
    scanTask?.cancel()
    scanTask = nil
    manager.stopScanning()
    ThothRoomNodeService.shared.setEnabled(false)
    ThothWatchService.shared.setEnabled(false)
    cancellables.removeAll()
    releasePendant()
  }

  /// Merge the brain's view of device liveness with what BLE sees locally.
  func noteTimelineDevices(_ names: [(String, Date)]) {
    for (name, ts) in names where ts > (lastSeen[name] ?? .distantPast) {
      lastSeen[name] = ts
    }
  }

  func fleet(brainConnected: Bool) -> [EdgeFleetMember] {
    var members = [
      EdgeFleetMember(
        role: .brain, link: brainConnected ? .connected : .offline,
        detail: brainConnected ? "session active" : nil)
    ]
    if let roomSeen = lastSeen["room"] ?? lastSeen["room1"] ?? lastSeen["Room node"] {
      members.append(EdgeFleetMember(role: .room, link: .seen(roomSeen)))
    }
    members.append(EdgeFleetMember(role: .necklace, link: necklaceLink, detail: necklace?.displayName))
    for role in [EdgeFleetRole.watch, .earbuds] {
      let detail: String?
      if role == .watch {
        detail = ThothWatchService.shared.detailLabel
      } else {
        detail = nil
      }
      members.append(EdgeFleetMember(role: role, link: wearableLink(role), detail: detail))
    }
    return members
  }

  private var necklaceLink: EdgeFleetLink {
    if necklaceStreaming || connection != nil { return .connected }
    if necklace != nil { return .nearby }
    if let seen = lastSeen["necklace"] ?? lastSeen["pendant"] { return .seen(seen) }
    return .offline
  }

  private func wearableLink(_ role: EdgeFleetRole) -> EdgeFleetLink {
    let hints: [String]
    switch role {
    case .watch: hints = ["watch", "infinitime", "pinetime"]
    case .earbuds: hints = ["earbuds", "buds", "pinebuds"]
    default: return .offline
    }
    // The watch owns a live GATT link through ThothWatchService — that trumps
    // advertisement presence for its fleet dot.
    if role == .watch, ThothWatchService.shared.isConnected { return .connected }
    let bleMatch = discovered.contains { d in
      let name = d.displayName.lowercased()
      return hints.contains(where: name.contains)
    }
    if bleMatch { return .nearby }
    for hint in hints {
      if let seen = lastSeen[hint] { return .seen(seen) }
    }
    for (device, seen) in lastSeen
    where hints.contains(where: { device.lowercased().contains($0) }) {
      return .seen(seen)
    }
    return .offline
  }

  private func pickNecklace(from devices: [BtDevice]) {
    guard hostNecklace, connection == nil, linkTask == nil else { return }
    let candidate = devices.first {
      [.friendPendant, .omi, .limitless].contains($0.type)
    }
    guard necklace?.id != candidate?.id else { return }
    necklace = candidate
    if let candidate { linkNecklace(candidate) }
  }

  /// Connect to the pendant, stream audio, decode, transcribe on the Edge and
  /// ingest transcript + recording observations into the timeline.
  private func linkNecklace(_ device: BtDevice) {
    linkTask?.cancel()
    sessionGeneration &+= 1
    let generation = sessionGeneration
    linkTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.sessionGeneration == generation {
          self.linkTask = nil
          self.necklace = nil
        }
      }
      guard let conn = DeviceConnectionFactory.create(
        device: device, sessionGeneration: generation)
      else {
        self.logger.info("No peripheral for \(device.displayName)")
        return
      }
      do {
        try await conn.connect()
        guard !Task.isCancelled, self.hostNecklace, self.sessionGeneration == generation else {
          await conn.disconnect()
          return
        }
        self.connection = conn
        self.postObservation(
          kind: "audio", device: "necklace", label: "Necklace connected to this Mac")
        let codec = await conn.getAudioCodec()
        guard !Task.isCancelled, self.hostNecklace, self.sessionGeneration == generation else { return }
        let decoder = AudioDecoderFactory.createDecoder(for: codec)
        self.necklaceCodecSupported = AudioDecoderFactory.hasFullSupport(codec)
        if !self.necklaceCodecSupported {
          self.logger.info("Necklace codec \(codec.rawValue) has no full decoder; presence only")
          self.postObservation(
            kind: "audio", device: "necklace",
            label: "Streaming audio (codec \(codec.name), decode pending)")
          self.finishLink(conn: conn)
          return
        }
        self.necklaceStreaming = true
        self.postObservation(kind: "audio", device: "necklace", label: "Recording started")
        await self.consumeAudio(conn: conn, decoder: decoder, sampleRate: decoder?.outputSampleRate ?? 16000)
      } catch {
        self.logger.debug("Necklace link ended: \(error.localizedDescription)")
      }
      if self.sessionGeneration == generation { self.finishLink(conn: conn) }
    }
  }

  private func consumeAudio(conn: DeviceConnection, decoder: AudioCodecDecoder?, sampleRate: Int) async {
    var pcm = [Int16]()
    var lastFlush = Date()
    do {
      for try await frame in conn.getAudioStream() {
        if Task.isCancelled { break }
        if let decoded = decoder?.decode(frame) { pcm.append(contentsOf: decoded) }
        // ~5 s of PCM16 mono per whisper chunk
        let targetSamples = sampleRate * 5
        if pcm.count >= targetSamples || Date().timeIntervalSince(lastFlush) > 8 {
          let chunk = Array(pcm.prefix(targetSamples))
          pcm.removeFirst(min(chunk.count, pcm.count))
          lastFlush = Date()
          if !chunk.isEmpty { await self.transcribeChunk(chunk, sampleRate: sampleRate) }
        }
      }
    } catch {
      logger.debug("Necklace audio stream error: \(error.localizedDescription)")
    }
  }

  private func transcribeChunk(_ samples: [Int16], sampleRate: Int) async {
    guard let token = Self.currentToken else { return }
    var bytes = Data(capacity: samples.count * 2)
    for sample in samples {
      withUnsafeBytes(of: sample.littleEndian) { bytes.append(contentsOf: $0) }
    }
    let wav = ChatVideoSampler.wavHeader(pcmBytes: bytes.count, sampleRate: UInt32(sampleRate)) + bytes
    do {
      let result = try await Self.currentClient?.transcribe(
        token: token, wav: wav, device: "Necklace")
      let trimmed = (result?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      lastTranscript = trimmed
      // The brain keeps the raw WAV under the conversation id — the marker
      // lets timeline clients resolve playback via GET v1/edge/audio/{id}.
      var detail = trimmed
      if let audioId = result?.conversationId, !audioId.isEmpty {
        detail += "\nAudio: \(audioId)"
      }
      postObservation(
        kind: "audio", device: "necklace", label: "Transcript", detail: detail)
    } catch {
      logger.debug("Edge transcribe failed: \(error.localizedDescription)")
    }
  }

  private func finishLink(conn: DeviceConnection) {
    necklaceStreaming = false
    connection = nil
    Task { await conn.disconnect() }
    if lastTranscript != nil || necklaceCodecSupported {
      postObservation(kind: "audio", device: "necklace", label: "Recording stopped")
    }
  }

  private func postObservation(kind: String, device: String, label: String, detail: String? = nil) {
    guard let token = Self.currentToken else { return }
    let observation = EdgeTimelineClient.TimelineObservation(
      id: "mac:\(UUID().uuidString)", ts: Date().ISO8601Format(),
      kind: kind, device: device, label: label, detail: detail,
      sourceId: "mac.ble")
    Task {
      try? await Self.currentClient?.ingestObservations(token: token, observations: [observation])
    }
  }

  /// The edge window publishes the active client+token here so the bridge can
  /// reach the brain without owning sign-in. All access stays on MainActor.
  static var currentClient: EdgeTimelineClient?
  static var currentToken: String?
}
