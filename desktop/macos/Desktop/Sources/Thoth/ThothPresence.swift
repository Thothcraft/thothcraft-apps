import Foundation

/// The single state shown by the persistent status icon on every desktop
/// platform: what Thoth is doing, collapsed to five owner-facing states.
enum ThothPresence: String, Equatable {
  case available, working, listening, attention, disconnected

  var label: String {
    switch self {
    case .available: return "Available"
    case .working: return "Working"
    case .listening: return "Listening"
    case .attention: return "Needs attention"
    case .disconnected: return "Disconnected"
    }
  }

  /// Attention outranks everything (the owner must act), then a dead link,
  /// then live audio capture (privacy-relevant), then background work.
  static func derive(connected: Bool, taskStatuses: [String], listening: Bool) -> ThothPresence {
    if taskStatuses.contains(where: { $0 == "waiting" || $0 == "pending_approval" }) { return .attention }
    if !connected { return .disconnected }
    if listening { return .listening }
    if taskStatuses.contains(where: { $0 == "running" || $0 == "queued" }) { return .working }
    return .available
  }
}

/// Signals produced by surfaces other than the status bar (the main window's
/// necklace stream) that feed the shared presence.
@MainActor
final class ThothPresenceSignals: ObservableObject {
  static let shared = ThothPresenceSignals()
  @Published var listening = false
}
