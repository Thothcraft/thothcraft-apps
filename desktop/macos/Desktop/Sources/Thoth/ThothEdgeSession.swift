import Combine
import Foundation

/// Lightweight Edge Brain session for the status-bar surface — mints a token
/// from the provisioned access key, keeps a short task list warm, and exposes
/// one-shot actions for the popover. Unlike `EdgeTimelineHome` this holds no
/// UI state, so the popover and any other menu-bar surfaces share it.
@MainActor
final class ThothEdgeSession: ObservableObject {
  enum Phase: Equatable {
    case unavailable  // edge profile not configured for this bundle
    case needsKey     // endpoint set but no access key to mint a token
    case connecting
    case ready
    case failed(String)
  }

  @Published private(set) var phase: Phase = .unavailable
  @Published private(set) var tasks: [EdgeTimelineClient.LocalTask] = []
  @Published private(set) var lastReply: String?
  @Published private(set) var asking = false
  @Published private(set) var thothTasks: [EdgeTimelineClient.ThothTask] = []
  @Published private(set) var presence: ThothPresence = .disconnected
  private var linkUp = false
  private var listeningWatch: AnyCancellable?

  let client: EdgeTimelineClient?
  private var token = ""
  private var pollTask: Task<Void, Never>?
  private var accessKey = ""

  init() {
    client = EdgeDesktopProfile.endpoint.flatMap { EdgeTimelineClient(endpoint: $0) }
    listeningWatch = ThothPresenceSignals.shared.$listening.sink { [weak self] _ in
      Task { @MainActor in self?.updatePresence() }
    }
  }

  private func updatePresence() {
    presence = ThothPresence.derive(
      connected: linkUp, taskStatuses: thothTasks.map(\.status),
      listening: ThothPresenceSignals.shared.listening)
  }

  /// Kick off session setup once the popover (or app) is live. Safe to call
  /// repeatedly — a live token short-circuits.
  func start() {
    guard client != nil else {
      phase = .unavailable
      return
    }
    guard token.isEmpty else {
      phase = .ready
      return
    }
    BundleEnvironment.loadIfNeeded()
    if let seeded = getenv("THOTH_EDGE_ACCESS_KEY") {
      let key = String(cString: seeded).trimmingCharacters(in: .whitespacesAndNewlines)
      if !key.isEmpty {
        accessKey = key
        connect()
        return
      }
    }
    phase = .needsKey
  }

  func signIn(key: String) {
    accessKey = key
    connect()
  }

  private func connect() {
    guard let client, !accessKey.isEmpty else {
      phase = .needsKey
      return
    }
    phase = .connecting
    Task {
      do {
        token = try await client.signIn(secret: accessKey)
        phase = .ready
        startPolling()
      } catch {
        phase = .failed("Edge Brain unreachable — check it is running")
        linkUp = false
        updatePresence()
        // A seeded key retries quietly instead of leaving the icon dark.
        try? await Task.sleep(for: .seconds(20))
        if token.isEmpty { connect() }
      }
    }
  }

  private func startPolling() {
    pollTask?.cancel()
    let ownerToken = token
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.reloadTasks(ownerToken)
        try? await Task.sleep(for: .seconds(8))
      }
    }
  }

  private func reloadTasks(_ ownerToken: String) async {
    guard let client else { return }
    do {
      async let local = client.listTasks(token: ownerToken)
      async let graph = client.thothTasks(token: ownerToken)
      let (latest, graphs) = try await (local, graph)
      guard !Task.isCancelled, token == ownerToken else { return }
      tasks = latest.sorted { $0.createdAt > $1.createdAt }
      thothTasks = graphs
      linkUp = true
      updatePresence()
      if phase == .failed("") || phase != .ready { phase = .ready }
    } catch {
      linkUp = false
      updatePresence()
      if token == ownerToken, tasks.isEmpty {
        // Keep a stale-but-usable session on transient drops.
      }
    }
  }

  /// Ask the brain a question — posts to the shared chat stream.
  func ask(_ text: String) {
    guard let client, !token.isEmpty else { return }
    let ownerToken = token
    asking = true
    Task {
      defer { asking = false }
      do {
        try await client.send(token: ownerToken, text: text, interval: nil)
        guard token == ownerToken else { return }
        let messages = try await client.messages(token: ownerToken)
        lastReply = messages.last(where: { $0.sender != "human" })?.text
      } catch {
        lastReply = nil
      }
    }
  }

  /// Queue a local task on the edge brain (the ticket path).
  func runTask(_ prompt: String) {
    guard let client, !token.isEmpty else { return }
    let ownerToken = token
    Task {
      _ = try? await client.runTask(token: ownerToken, prompt: prompt, inputNames: [])
      await reloadTasks(ownerToken)
    }
  }
}
