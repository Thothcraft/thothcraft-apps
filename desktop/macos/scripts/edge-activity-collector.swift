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
  let source_id: String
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
      let row = Observation(
        id: "macos:\(config.device):foreground:\(minute)", ts: now, kind: "digital", device: config.device,
        label: String(app.prefix(120)), source_id: "macos.foreground_application")
      let pending = spool.appendingPathComponent("\(minute).json")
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
