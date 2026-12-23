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
}
