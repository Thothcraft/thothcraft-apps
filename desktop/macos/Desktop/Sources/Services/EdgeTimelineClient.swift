import Foundation

struct EdgeTimelineClient {
  struct Timeline: Decodable, Sendable {
    struct Minute: Decodable, Identifiable, Sendable {
      struct Observation: Decodable, Identifiable, Sendable {
        let id: String
        let kind: String
        let device: String
        let label: String
        let detail: String?
        let confidence: Double?
      }

      let minute: Date
      let status: String
      let observations: [Observation]
      var id: Date { minute }
      var end: Date { minute.addingTimeInterval(60) }
    }

    struct Report: Decodable, Sendable {
      let start: Date
      let end: Date
      let status: String
      let summary: String?
    }

    let minutes: [Minute]
    let reports: [Report]
    let truncated: Bool
  }

  struct ChatMessage: Decodable, Identifiable, Sendable {
    let id: String
    let sender: String
    let text: String
  }

  struct FileEndpoint: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let url: String
    let token: String
    let label: String?
  }

  struct LocalTask: Decodable, Identifiable, Sendable {
    struct Input: Codable, Sendable {
      let name: String
      var path: String? = nil
      var endpoint: String? = nil
      var text: String? = nil
    }

    let taskId: String
    let prompt: String
    let createdAt: TimeInterval
    let inputs: [Input]
    let state: String
    let model: String?
    let files: [String]
    var id: String { taskId }
    var created: Date { Date(timeIntervalSince1970: createdAt) }
  }

  struct FileEntry: Decodable, Identifiable, Sendable {
    let name: String
    let dir: Bool
    let size: Double?
    let mtime: Double?
    var id: String { name }

    private enum CodingKeys: String, CodingKey { case name, dir, type, size, mtime }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      name = try container.decode(String.self, forKey: .name)
      // Servers disagree on the shape: the desktop file server sends
      // {dir:true} while the mac bridge sends {type:"dir"}.
      if let flag = try? container.decode(Bool.self, forKey: .dir) {
        dir = flag
      } else {
        dir = (try? container.decode(String.self, forKey: .type)) == "dir"
      }
      size = (try? container.decodeIfPresent(Double.self, forKey: .size)) ?? nil
      mtime = (try? container.decodeIfPresent(Double.self, forKey: .mtime)) ?? nil
    }
  }

  struct ReportConfig: Decodable, Sendable {
    let intervalMinutes: Int
    let fields: [String]
    let catalog: [String: String]
  }

  struct TimelineObservation: Encodable, Sendable {
    let id: String
    let ts: String
    let kind: String
    let device: String
    let label: String
    var detail: String? = nil
    var sourceId: String? = nil
  }

  struct LocalTaskStatus: Decodable, Sendable {
    let taskId: String
    let state: String
    let activity: String
    let files: [String]
  }

  enum Failure: LocalizedError {
    case credentials, malformedResponse, unavailable

    var errorDescription: String? {
      switch self {
      case .credentials: return "Sign in to Edge Brain again."
      case .malformedResponse: return "Edge Brain returned an unexpected response."
      case .unavailable: return "Edge Brain could not complete the request."
      }
    }
  }

  private final class TransportDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  private let endpoint: URL
  private let session = URLSession(configuration: .ephemeral, delegate: TransportDelegate(), delegateQueue: nil)

  init?(endpoint: String) {
    guard let parts = URLComponents(string: endpoint), let url = parts.url,
      let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
      parts.scheme == "https" || (parts.scheme == "http" && Self.isLocalOrPrivateHost(host))
    else { return nil }
    self.endpoint = url
  }

  func signIn(secret: String) async throws -> String {
    struct Session: Decodable { let accessToken: String }
    let data = try await request("v1/edge/session", body: ["secret": secret])
    return try Self.decoder().decode(Session.self, from: data).accessToken
  }

  func timeline(token: String, minutes: Int, end: Date?) async throws -> Timeline {
    var query = [URLQueryItem(name: "minutes", value: String(minutes))]
    if let end {
      query.append(URLQueryItem(name: "end", value: Self.timestamp(end)))
    }
    let data = try await request("v1/local/timeline", token: token, query: query)
    return try Self.decoder().decode(Timeline.self, from: data)
  }

  func messages(token: String) async throws -> [ChatMessage] {
    let data = try await request("v2/messages", token: token, query: [URLQueryItem(name: "limit", value: "30")])
    return try Self.decoder().decode([ChatMessage].self, from: data)
  }

  func listTasks(token: String) async throws -> [LocalTask] {
    struct List: Decodable { let tasks: [LocalTask] }
    let data = try await request("v1/local-tasks", token: token)
    return try Self.decoder().decode(List.self, from: data).tasks
  }

  func runTask(token: String, prompt: String, inputNames: [String]) async throws -> String {
    struct Run: Encodable {
      struct Input: Encodable { let name: String }
      let prompt: String
      let inputs: [Input]
    }
    struct Started: Decodable { let taskId: String }
    let data = try await request(
      "v1/local-tasks/run", token: token,
      body: Run(prompt: prompt, inputs: inputNames.map { Run.Input(name: $0) }),
      timeout: 30
    )
    return try Self.decoder().decode(Started.self, from: data).taskId
  }

  func taskStatus(token: String, taskId: String) async throws -> LocalTaskStatus {
    let data = try await request("v1/local-tasks/\(taskId)/status", token: token)
    return try Self.decoder().decode(LocalTaskStatus.self, from: data)
  }

  func taskFile(token: String, taskId: String, path: String) async throws -> String {
    let data = try await request(
      "v1/local-tasks/\(taskId)/file", token: token,
      query: [URLQueryItem(name: "path", value: path)]
    )
    return String(data: data, encoding: .utf8) ?? ""
  }

  func send(token: String, text: String, interval: DateInterval?) async throws {
    struct Message: Encodable {
      struct Context: Encodable {
        let type = "timeline"
        let startDate: String
        let endDate: String
      }

      let text: String
      let context: Context?
    }

    let body = Message(text: text, context: interval.map {
      Message.Context(startDate: Self.timestamp($0.start), endDate: Self.timestamp($0.end))
    })
    let data = try await request("v2/messages", token: token, body: body, timeout: 180)
    guard String(data: data, encoding: .utf8)?.split(whereSeparator: \.isNewline).contains(where: {
      $0.hasPrefix("done: ")
    }) == true else { throw Failure.unavailable }
  }

  func devices(token: String) async throws -> [String] {
    struct Devices: Decodable { let devices: [DeviceName] }
    struct DeviceName: Decodable { let name: String?; let deviceId: String? }
    let data = try await request("v1/devices", token: token)
    return try Self.decoder().decode(Devices.self, from: data).devices.compactMap {
      $0.name ?? $0.deviceId
    }
  }

  func fileEndpoints(token: String) async throws -> [FileEndpoint] {
    struct Endpoints: Decodable { let endpoints: [FileEndpoint] }
    let data = try await request("v2/files/endpoints", token: token)
    return try Self.decoder().decode(Endpoints.self, from: data).endpoints
  }

  func tasks(token: String) async throws -> [LocalTask] {
    struct Tasks: Decodable { let tasks: [LocalTask] }
    let data = try await request("v1/local-tasks", token: token)
    return try Self.decoder().decode(Tasks.self, from: data).tasks
  }

  @discardableResult
  func runTask(token: String, prompt: String, inputs: [LocalTask.Input]) async throws -> String {
    struct Run: Encodable { let prompt: String; let inputs: [LocalTask.Input] }
    struct Started: Decodable { let taskId: String }
    let data = try await request(
      "v1/local-tasks/run", token: token, body: Run(prompt: prompt, inputs: inputs), timeout: 30)
    return try Self.decoder().decode(Started.self, from: data).taskId
  }

  /// Reads a file through a registered file endpoint (e.g. task artifacts under `tasks/`).
  func readTaskFile(endpoint: FileEndpoint, path: String) async throws -> String {
    let data = try await endpointRequest(
      endpoint, path: "/files/read", query: [URLQueryItem(name: "path", value: path)])
    return String(decoding: data, as: UTF8.self)
  }

  /// Lists a directory on a registered file endpoint (`{url}/files?path=`).
  func listDir(endpoint: FileEndpoint, path: String) async throws -> [FileEntry] {
    struct Listing: Decodable { let entries: [FileEntry]? }
    let data = try await endpointRequest(
      endpoint, path: "/files", query: [URLQueryItem(name: "path", value: path)])
    return try Self.decoder().decode(Listing.self, from: data).entries ?? []
  }

  /// Downloads raw file bytes from an endpoint (`{url}/files/read?path=`).
  func fileData(endpoint: FileEndpoint, path: String) async throws -> Data {
    try await endpointRequest(
      endpoint, path: "/files/read", query: [URLQueryItem(name: "path", value: path)])
  }

  /// The owner's report template (which context fields the agent fills, cadence).
  func reportConfig(token: String) async throws -> ReportConfig {
    let data = try await request("v1/local/timeline/report-config", token: token)
    return try Self.decoder().decode(ReportConfig.self, from: data)
  }

  /// Persists a report template; nil fields/interval keep their current values.
  func putReportConfig(token: String, intervalMinutes: Int?, fields: [String]?) async throws -> ReportConfig {
    struct Body: Encodable { let intervalMinutes: Int?; let fields: [String]? }
    let data = try await request(
      "v1/local/timeline/report-config", token: token,
      body: Body(intervalMinutes: intervalMinutes, fields: fields), method: "PUT")
    return try Self.decoder().decode(ReportConfig.self, from: data)
  }

  private func endpointRequest(
    _ endpoint: FileEndpoint, path: String, query: [URLQueryItem]
  ) async throws -> Data {
    guard var parts = URLComponents(string: endpoint.url + path) else { throw Failure.malformedResponse }
    parts.queryItems = query
    guard let url = parts.url else { throw Failure.malformedResponse }
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw Failure.unavailable }
    return data
  }

  /// Ingests collector observations into the unified timeline.
  func ingestObservations(token: String, observations: [TimelineObservation]) async throws {
    struct Body: Encodable { let observations: [TimelineObservation] }
    _ = try await request(
      "v1/local/timeline/observations", token: token, body: Body(observations: observations),
      timeout: 20)
  }

  struct Transcription: Decodable {
    let text: String?
    let conversationId: String?
  }

  /// Sends WAV audio to the Edge whisper and returns the transcript text
  /// plus the id of the stored recording (GET v1/edge/audio/{id}).
  func transcribe(token: String, wav: Data, device: String = "Desktop") async throws -> Transcription {
    var url = endpoint.appendingPathComponent("v1/edge/transcribe")
    url.append(queryItems: [URLQueryItem(name: "device", value: device)])
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    request.httpBody = wav
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if status == 401 { throw Failure.credentials }
    guard (200..<300).contains(status) else { throw Failure.unavailable }
    return try Self.decoder().decode(Transcription.self, from: data)
  }


  // MARK: - Thoth task graph (/v1/thoth)

  struct ThothStep: Decodable {
    let id: String
    let kind: String
    let title: String
    let status: String
    let needs: [String]?
    let ask: String?
    let progress: String?
    let output: String?
    let verified: String?
  }

  struct ThothTask: Decodable, Identifiable {
    struct Progress: Decodable { let done: Int; let total: Int }
    let id: String
    let title: String
    let template: String?
    let status: String
    let source: String?
    let error: String?
    let params: [String: String]?
    let created: TimeInterval?
    let updated: TimeInterval?
    let steps: [ThothStep]?
    let progress: Progress?
    let mermaid: String?
  }

  struct ThothChatResult: Decodable {
    let mode: String
    let reply: String?
    let task: ThothTask?
  }

  /// Conversational entry point: fast reply, or a pending-approval task graph.
  func thothChat(token: String, text: String) async throws -> ThothChatResult {
    struct Body: Encodable { let text: String; let source: String }
    let data = try await request(
      "v1/thoth/chat", token: token,
      body: Body(text: text, source: "macos"), timeout: 620)
    return try Self.decoder().decode(ThothChatResult.self, from: data)
  }

  func thothTasks(token: String) async throws -> [ThothTask] {
    struct List: Decodable { let tasks: [ThothTask] }
    let data = try await request("v1/thoth/tasks", token: token)
    return try Self.decoder().decode(List.self, from: data).tasks
  }

  @discardableResult
  func controlThothTask(
    token: String, taskId: String, action: String,
    text: String = "", step: String? = nil, approve: Bool? = nil
  ) async throws -> ThothTask {
    struct Body: Encodable {
      let action: String
      let text: String
      let step: String?
      let approve: Bool?
    }
    let data = try await request(
      "v1/thoth/tasks/\(taskId)/control", token: token,
      body: Body(action: action, text: text, step: step, approve: approve))
    return try Self.decoder().decode(ThothTask.self, from: data)
  }

  private func request(
    _ path: String, token: String? = nil, query: [URLQueryItem] = [],
    body: (any Encodable)? = nil, method: String? = nil, timeout: TimeInterval = 10
  ) async throws -> Data {
    guard var parts = URLComponents(url: endpoint.appendingPathComponent(path), resolvingAgainstBaseURL: false)
    else { throw Failure.malformedResponse }
    if !query.isEmpty { parts.queryItems = query }
    guard let url = parts.url else { throw Failure.malformedResponse }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let body {
      let encoder = JSONEncoder()
      encoder.keyEncodingStrategy = .convertToSnakeCase
      request.httpMethod = method ?? "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try encoder.encode(body)
    }
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if status == 401 { throw Failure.credentials }
    guard (200..<300).contains(status) else { throw Failure.unavailable }
    return data
  }

  private static func isLocalOrPrivateHost(_ host: String) -> Bool {
    if ["127.0.0.1", "localhost", "::1"].contains(host) || host.hasSuffix(".local") {
      return true
    }
    let octets = host.split(separator: ".").compactMap { Int($0) }
    guard octets.count == 4 else { return false }
    return octets[0] == 10
      || (octets[0] == 192 && octets[1] == 168)
      || (octets[0] == 172 && (16...31).contains(octets[1]))
      || (octets[0] == 169 && octets[1] == 254)
  }

  private static func timestamp(_ date: Date) -> String {
    date.ISO8601Format()
  }

  private static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .custom { decoder in
      let value = try decoder.singleValueContainer().decode(String.self)
      if let stamp = try? Date(value, strategy: .iso8601) { return stamp }
      return try Date(value, strategy: .iso8601.time(includingFractionalSeconds: true))
    }
    return decoder
  }
}

