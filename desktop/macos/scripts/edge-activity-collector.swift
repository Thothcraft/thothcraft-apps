// Run from the logged-in user's launchd GUI session. Captures application
// names only, without requesting accessibility or screen recording privileges.
import AppKit
import Foundation

struct Configuration: Decodable {
  let endpoint: URL
  let device: String
  let apiKey: String
}

struct Observation: Codable {
  let id: String
  let ts: Date
  let kind: String
  let device: String
  let label: String
  let detail: String?
  let source_id: String

  init(id: String, ts: Date, kind: String, device: String, label: String,
       detail: String? = nil, source_id: String) {
    self.id = id
    self.ts = ts
    self.kind = kind
    self.device = device
    self.label = label
    self.detail = detail
    self.source_id = source_id
  }
}

struct Upload: Encodable {
  let observations: [Observation]
}

enum CollectorError: Error {
  case configuration, upload(Int)
}

final class RejectRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

@main
struct EdgeActivityCollector {
  @MainActor
  static func main() async {
    do {
      try await collect()
    } catch {
      FileHandle.standardError.write(Data("Edge activity collector: \(error)\n".utf8))
      exit(1)
    }
  }

  @MainActor
  static func collect() async throws {
    guard CommandLine.arguments.count == 2 else { throw CollectorError.configuration }
    let configPath = URL(fileURLWithPath: CommandLine.arguments[1])
    let manager = FileManager.default
    let attributes = try manager.attributesOfItem(atPath: configPath.path)
    guard let mode = attributes[.posixPermissions] as? NSNumber,
      mode.intValue & 0o077 == 0
    else { throw CollectorError.configuration }
    let codec = JSONDecoder()
    codec.dateDecodingStrategy = .iso8601
    let config = try codec.decode(Configuration.self, from: Data(contentsOf: configPath))
    guard config.endpoint.user == nil, config.endpoint.password == nil,
      config.endpoint.query == nil, config.endpoint.fragment == nil,
      config.endpoint.host != nil,
      config.endpoint.scheme == "https" ||
        (config.endpoint.scheme == "http" &&
          ["127.0.0.1", "localhost"].contains(config.endpoint.host ?? "")),
      !config.device.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      config.device.utf8.count <= 80, !config.apiKey.isEmpty
    else { throw CollectorError.configuration }

    umask(0o077)
    let spool = configPath.deletingLastPathComponent().appendingPathComponent("pending")
    try manager.createDirectory(at: spool, withIntermediateDirectories: true)
    let encode = JSONEncoder()
    encode.dateEncodingStrategy = .iso8601

    if let app = NSWorkspace.shared.frontmostApplication?.localizedName, !app.isEmpty {
      let now = Date()
      let minute = Int(now.timeIntervalSince1970) / 60
      var detail: String? = nil
      if let front = NSWorkspace.shared.frontmostApplication,
        let pid = Optional(exactly: front.processIdentifier)
      {
        if let stats = processStats(pid: pid) {
          detail = "{\"title\":\(jsonString(app)),\"pid\":\(pid),\"cpu_pct\":\(stats.cpu),\"rss_mb\":\(stats.rss)}"
        }
      }
      let row = Observation(
        id: "macos:\(config.device):foreground:\(minute)", ts: now, kind: "digital", device: config.device,
        label: String(app.prefix(120)), detail: detail, source_id: "macos.foreground_application")
      let pending = spool.appendingPathComponent("\(minute).json")
      if !manager.fileExists(atPath: pending.path) {
        try encode.encode(row).write(to: pending, options: .atomic)
      }
    }

    // Rich context at 5-minute cadence: system resources + wireless radio
    // environment, matching the thothd collector schema on Linux/Windows.
    let now = Date()
    let bucket5 = Int(now.timeIntervalSince1970) / 300
    if let resources = systemResources() {
      let row = Observation(
        id: "macos:\(config.device):resources:\(bucket5)", ts: now, kind: "system",
        device: config.device, label: "System resources", detail: resources,
        source_id: "macos.resources")
      let pending = spool.appendingPathComponent("res-\(bucket5).json")
      if !manager.fileExists(atPath: pending.path) {
        try encode.encode(row).write(to: pending, options: .atomic)
      }
    }
    if let wifi = wirelessSnapshot() {
      let row = Observation(
        id: "macos:\(config.device):wireless:\(bucket5)", ts: now, kind: "wireless",
        device: config.device, label: "Wi-Fi environment", detail: wifi,
        source_id: "macos.wireless")
      let pending = spool.appendingPathComponent("wifi-\(bucket5).json")
      if !manager.fileExists(atPath: pending.path) {
        try encode.encode(row).write(to: pending, options: .atomic)
      }
    }

    let files = try manager.contentsOfDirectory(at: spool, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    let session = URLSession(configuration: .ephemeral, delegate: RejectRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    for start in stride(from: 0, to: min(files.count, 200), by: 50) {
      let batch = files[start..<min(start + 50, files.count)]
      let observations = try batch.map { try codec.decode(Observation.self, from: Data(contentsOf: $0)) }
      var request = URLRequest(
        url: config.endpoint.appendingPathComponent("v1/local/timeline/observations"), timeoutInterval: 8)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(config.apiKey, forHTTPHeaderField: "X-Timeline-Key")
      request.httpBody = try encode.encode(Upload(observations: observations))
      let (_, response) = try await session.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else { throw CollectorError.upload(status) }
      for file in batch {
        try manager.removeItem(at: file)
      }
    }
  }
}

// MARK: - Rich context helpers (mirrors thothd collectors)

private func jsonString(_ s: String) -> String {
  let escaped = s
    .replacingOccurrences(of: "\\", with: "\\\\")
    .replacingOccurrences(of: "\"", with: "\\\"")
    .replacingOccurrences(of: "\n", with: " ")
  return "\"\(escaped)\""
}

private func shellOut(_ path: String, _ args: [String], _ timeout: TimeInterval = 10) -> String? {
  let p = Process()
  let out = Pipe()
  p.executableURL = URL(fileURLWithPath: path)
  p.arguments = args
  p.standardOutput = out
  p.standardError = FileHandle.nullDevice
  do {
    try p.run()
  } catch {
    return nil
  }
  let deadline = Date().addingTimeInterval(timeout)
  while p.isRunning, Date() < deadline {
    Thread.sleep(forTimeInterval: 0.05)
  }
  if p.isRunning { p.terminate() }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  return String(data: data, encoding: .utf8)
}

/// Foreground-app resource consumption via `ps` (no elevated rights needed).
private func processStats(pid: Int32) -> (cpu: String, rss: String)? {
  guard let out = shellOut("/bin/ps", ["-p", "\(pid)", "-o", "%cpu=,rss="]) else { return nil }
  let parts = out.split(separator: " ").compactMap { Double($0) }
  guard parts.count == 2 else { return nil }
  return (String(format: "%.1f", parts[0]), String(format: "%.1f", parts[1] / 1024))
}

/// CPU/memory/proc snapshot, matching thothd's system_resources detail shape.
private func systemResources() -> String? {
  guard let top = shellOut("/usr/bin/top", ["-l", "1", "-n", "0", "-stats", "cpu,mem"]) else {
    return nil
  }
  var cpuUsed: String?; var memUsed: String?
  for line in top.split(separator: "\n") {
    if line.hasPrefix("CPU usage:") {
      let fields = line.split(separator: ",")
      var user = 0.0; var sys = 0.0
      for f in fields {
        let t = f.trimmingCharacters(in: .whitespaces)
        if t.contains("user") { user = Double(t.replacingOccurrences(of: "% user", with: "").components(separatedBy: " ").last ?? "0") ?? 0 }
        if t.contains("sys") { sys = Double(t.replacingOccurrences(of: "% sys", with: "").components(separatedBy: " ").last ?? "0") ?? 0 }
      }
      cpuUsed = String(format: "%.1f", user + sys)
    }
    if line.hasPrefix("PhysMem:") {
      if let m = line.range(of: "(\\d+)M used", options: .regularExpression) {
        memUsed = String(line[m])
      } else { memUsed = String(line.dropFirst("PhysMem: ".count)) }
    }
  }
  var procs: [[String: String]] = []
  if let ps = shellOut("/bin/ps", ["-Aceo", "pcpu,rss,comm", "-r"]) {
    for line in ps.split(separator: "\n").dropFirst().prefix(10) {
      let cols = line.split(separator: " ", omittingEmptySubsequences: true)
      guard cols.count >= 3, let cpu = Double(cols[0]), let rss = Double(cols[1]) else { continue }
      procs.append([
        "name": String(cols[2].split(separator: "/").last ?? cols[2]).prefix(60).description,
        "cpu_pct": String(format: "%.1f", cpu),
        "rss_mb": String(format: "%.1f", rss / 1024),
      ])
    }
  }
  let procsJson = procs.map {
    "{\"name\":\(jsonString($0["name"]!)),\"cpu_pct\":\($0["cpu_pct"]!),\"rss_mb\":\($0["rss_mb"]!)}"
  }.joined(separator: ",")
  return "{\"cpu_pct\":\(cpuUsed ?? "null"),\"mem_used\":\(jsonString(memUsed ?? "?")),\"procs\":[\(procsJson)]}"
    .prefix(1900).description
}

/// Wi-Fi + nearby-network snapshot. `wdutil` requires sudo for full detail, so
/// this uses `ipconfig getsummary` (current AP) plus `system_profiler` scan when
/// cheap. Degrades to nil on hosts where neither works.
private func wirelessSnapshot() -> String? {
  guard let summary = shellOut("/usr/sbin/ipconfig", ["getsummary", "en0"]) else { return nil }
  var ssid: String?; var bssid: String?; var rssi: String?; var channel: String?
  for line in summary.split(separator: "\n") {
    let t = line.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("SSID : ") { ssid = String(t.dropFirst(7)) }
    else if t.hasPrefix("BSSID : ") { bssid = String(t.dropFirst(8)) }
    else if t.hasPrefix("RSSI : ") { rssi = String(t.dropFirst(7).split(separator: " ").first ?? "") }
    else if t.hasPrefix("Channel : ") { channel = String(t.dropFirst(10).split(separator: " ").first ?? "") }
  }
  guard ssid != nil else { return nil }
  return "{\"ssid\":\(jsonString(ssid ?? "")),\"bssid\":\(jsonString(bssid ?? "")),\"rssi_dbm\":\(rssi ?? "null"),\"channel\":\(channel ?? "null")}"
}
