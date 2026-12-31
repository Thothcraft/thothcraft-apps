import Foundation

struct EdgeTimelineClient {
  struct Timeline: Decodable, Sendable {
    struct Minute: Decodable, Identifiable, Sendable {
      struct Observation: Decodable, Identifiable, Sendable {
        let id: String
        let kind: String
        let device: String
        let label: String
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

  struct LocalTask: Decodable, Identifiable, Sendable {
    struct Input: Decodable, Sendable {
      let name: String
      let path: String?
    }

    let taskId: String
    let prompt: String
    let createdAt: Double
    let inputs: [Input]
    let state: String
    let model: String?
    let files: [String]
    var id: String { taskId }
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

  func companion(token: String, body: Data) async throws -> Data {
    try await request("v1/thoth/companion", token: token, raw: body, timeout: 42)
  }

  private func request(
    _ path: String, token: String? = nil, query: [URLQueryItem] = [],
    body: (any Encodable)? = nil, raw: Data? = nil, timeout: TimeInterval = 10
  ) async throws -> Data {
    guard var parts = URLComponents(url: endpoint.appendingPathComponent(path), resolvingAgainstBaseURL: false)
    else { throw Failure.malformedResponse }
    if !query.isEmpty { parts.queryItems = query }
    guard let url = parts.url else { throw Failure.malformedResponse }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let raw {
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = raw
    } else if let body {
      let encoder = JSONEncoder()
      encoder.keyEncodingStrategy = .convertToSnakeCase
      request.httpMethod = "POST"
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

