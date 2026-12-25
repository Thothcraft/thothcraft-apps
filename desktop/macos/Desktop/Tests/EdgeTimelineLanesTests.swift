import XCTest

@testable import Omi_Computer

final class EdgeTimelineLanesTests: XCTestCase {
  func testKindsMapToTheSharedDesktopLanes() {
    let kinds = ["browser", "audio", "room", "gps", "occupancy", "activity", "imu.window", "note.pin", "new-source"]
    XCTAssertEqual(
      kinds.map(EdgeTimelineLanes.lane(for:)),
      ["Digital", "Voice", "Physical", "Location", "Occupancy", "Activity", "Physical", "Pins", "System"])
  }

  func testDigitalExpandsPerDeviceInLaneOrder() {
    let rows = EdgeTimelineLanes.rows([
      (kind: "system", device: "Edge Brain"), (kind: "digital", device: "phone"),
      (kind: "occupancy", device: "Room1"), (kind: "digital", device: "laptop"),
    ])
    XCTAssertEqual(rows, ["Digital · laptop", "Digital · phone", "Occupancy", "System · Edge Brain"])
  }

  func testOccupancyStateAndDetailStatistics() {
    XCTAssertEqual(EdgeTimelineLanes.occupied(kind: "occupancy", label: "Room empty"), false)
    XCTAssertEqual(EdgeTimelineLanes.occupied(kind: "occupancy", label: "Room occupied"), true)
    XCTAssertNil(EdgeTimelineLanes.occupied(kind: "digital", label: "Room empty"))
    let stats = EdgeTimelineLanes.stats(#"{"distance":1.23456,"axes":{"x_std_g":0.0042},"samples":22}"#)
    XCTAssertEqual(stats?.map { "\($0.key)=\($0.value)" }, ["axes.x std g=0.004", "distance=1.235", "samples=22"])
    XCTAssertNil(EdgeTimelineLanes.stats("motion 10.5Hz n=22"))
  }

  func testDigestKeepsOnlyChangesAndHidesRoutineLanes() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let minutes: [(minute: Date, observations: [(kind: String, label: String)])] = [
      (t0.addingTimeInterval(60), [(kind: "browser", label: "Research manuscript"), (kind: "system", label: "load 3.1")]),
      (t0, [(kind: "room", label: "At home")]),
      (t0.addingTimeInterval(120), [(kind: "browser", label: "Research manuscript"), (kind: "transcript", label: "Model architecture")]),
      (t0.addingTimeInterval(180), [(kind: "agent", label: "Reviewed submissions"), (kind: "occupancy", label: "Room empty")]),
    ]
    let lines = EdgeTimelineLanes.digest(minutes).map { "\($0.category):\($0.label)" }
    XCTAssertEqual(lines, ["Physical:At home", "Digital:Research manuscript", "Verbal:Model architecture", "Agent:Reviewed submissions"])
  }

  func testDigestDropsIdentifiersAndSettlesJitter() {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let minutes: [(minute: Date, observations: [(kind: String, label: String)])] = [
      (t0, [(kind: "room", label: "Zone left"), (kind: "gps", label: "location.geo.v1")]),
      (t0.addingTimeInterval(60), [(kind: "room", label: "Zone right")]),
      (t0.addingTimeInterval(120), [(kind: "room", label: "Zone left")]),
      (t0.addingTimeInterval(600), [(kind: "room", label: "Kitchen")]),
    ]
    let lines = EdgeTimelineLanes.digest(minutes).map { "\($0.time.timeIntervalSince(t0)):\($0.label)" }
    XCTAssertEqual(lines, ["0.0:Zone left", "600.0:Kitchen"])
  }

  func testPresencePriority() {
    XCTAssertEqual(ThothPresence.derive(connected: false, taskStatuses: ["pending_approval"], listening: true), .attention)
    XCTAssertEqual(ThothPresence.derive(connected: false, taskStatuses: ["running"], listening: true), .disconnected)
    XCTAssertEqual(ThothPresence.derive(connected: true, taskStatuses: ["running"], listening: true), .listening)
    XCTAssertEqual(ThothPresence.derive(connected: true, taskStatuses: ["done", "queued"], listening: false), .working)
    XCTAssertEqual(ThothPresence.derive(connected: true, taskStatuses: ["done", "failed"], listening: false), .available)
  }
}
