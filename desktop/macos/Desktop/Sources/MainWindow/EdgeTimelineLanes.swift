import Foundation

/// Lane model shared with the Windows/Linux and phone timelines
/// (`desktop/windows/src/renderer/src/lib/workspace.ts` `laneFor`): same lane
/// order, kind→lane mapping, per-device rows and occupancy state.
enum EdgeTimelineLanes {
  static let order = [
    "Voice", "Digital", "Physical", "Occupancy", "Activity", "Location", "Calendar", "Tasks", "Pins", "System",
  ]
  /// Lanes rendered as one row per connected device.
  static let expandable: Set<String> = ["Digital", "System", "Location"]

  static func lane(for kind: String) -> String {
    func has(_ pattern: String) -> Bool {
      kind.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
    if has("pin|note") { return "Pins" }
    if has("calendar|meeting") { return "Calendar" }
    if has("agent|task|routine") { return "Tasks" }
    if has("audio|speech|transcript|voice") { return "Voice" }
    if has("gps|location") { return "Location" }
    if has("occupancy") { return "Occupancy" }
    if has("activity") { return "Activity" }
    if has("room|sensor|radar|motion|presence|wearable|physical|wireless|imu|ble\\b") { return "Physical" }
    if has("browser|digital|screen|file|window|app") { return "Digital" }
    return "System"
  }

  static func row(kind: String, device: String) -> String {
    let lane = lane(for: kind)
    return expandable.contains(lane) && !device.isEmpty ? "\(lane) · \(device)" : lane
  }

  /// Rows present in `pairs` (kind, device), in lane order then device name.
  static func rows(_ pairs: [(kind: String, device: String)]) -> [String] {
    let present = Set(pairs.map { row(kind: $0.kind, device: $0.device) })
    return order.flatMap { lane in
      present.filter { $0 == lane || $0.hasPrefix(lane + " · ") }.sorted()
    }
  }

  /// "Room occupied" / "Room empty" on the Occupancy lane; nil elsewhere.
  static func occupied(kind: String, label: String) -> Bool? {
    guard lane(for: kind) == "Occupancy" else { return nil }
    if label.range(of: "empty", options: .caseInsensitive) != nil { return false }
    if label.range(of: "occupied", options: .caseInsensitive) != nil { return true }
    return nil
  }

  /// Flattened statistics from a JSON object detail (`snr_db.R` → `7.900`);
  /// nil for plain-text details.
  static func stats(_ detail: String?) -> [(key: String, value: String)]? {
    guard let data = detail?.data(using: .utf8),
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return nil }
    var rows: [(key: String, value: String)] = []
    func format(_ value: Any) -> String {
      if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
        let double = number.doubleValue
        if double == double.rounded() { return String(Int(double)) }
        let digits = abs(double) >= 100 ? 0 : abs(double) >= 10 ? 1 : 3
        return String(format: "%.\(digits)f", double)
      }
      if let list = value as? [Any] { return list.map(format).joined(separator: ", ") }
      return "\(value)"
    }
    func walk(_ prefix: String, _ value: Any, _ depth: Int) {
      if let map = value as? [String: Any], depth < 3 {
        for key in map.keys.sorted() {
          walk(prefix.isEmpty ? key : "\(prefix).\(key)", map[key] as Any, depth + 1)
        }
      } else if !(value is NSNull) {
        rows.append((key: prefix.replacingOccurrences(of: "_", with: " "), value: format(value)))
      }
    }
    walk("", object, 0)
    return rows
  }
}
