import OmiTheme
import SwiftUI

/// Status-bar popover for the Thoth edge profile — the "dot" surface: one ask
/// field, a compact task strip, and live watch/edge connection pills. Opens on
/// left-click of the status item; right-click still gets the classic menu.
struct ThothPopoverView: View {
  @ObservedObject var session: ThothEdgeSession
  @ObservedObject var watch: ThothWatchService
  @ObservedObject var rooms: ThothRoomNodeService = .shared
  var openApp: () -> Void
  var openSettings: () -> Void

  @State private var draft = ""
  @State private var keyField = ""
  @State private var roomSSID = ""
  @State private var roomPSK = ""
  @State private var roomProvisionOpen = false
  @FocusState private var askFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider().opacity(0.4)
      askSection
      Divider().opacity(0.4)
      watchSection
      if !rooms.nodes.isEmpty || rooms.link != .idle {
        Divider().opacity(0.4)
        roomSection
      }
      Divider().opacity(0.4)
      tasksSection
      Divider().opacity(0.4)
      footer
    }
    .frame(width: 340)
    .background(.ultraThinMaterial)
    .onAppear {
      session.start()
      if watch.enabled == false { watch.setEnabled(true) }
      if rooms.enabled == false { rooms.setEnabled(true) }
      askFocused = session.phase == .ready
    }
  }

  // MARK: - Header

  private var header: some View {
    HStack(spacing: OmiSpacing.sm) {
      thothMark
        .frame(width: 26, height: 26)
      Text("Thoth").font(.system(size: 15, weight: .semibold))
      Spacer()
      edgePill
    }
    .padding(.horizontal, OmiSpacing.md)
    .padding(.vertical, OmiSpacing.sm)
  }

  private var thothMark: some View {
    Group {
      if let image = OmiBrandMarkAsset.templateImage(named: "thoth-mark") {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
      } else {
        ZStack {
          Circle().fill(Ink.primary)
          ForEach(0..<8, id: \.self) { i in
            Circle()
              .fill(Ink.primary)
              .frame(width: 2.6, height: 2.6)
              .offset(y: -8)
              .rotationEffect(.degrees(Double(i) * 45))
          }
        }
      }
    }
  }

  private var edgePill: some View {
    let (label, color): (String, Color) = {
      switch session.phase {
      case .ready: return ("Connected", .green)
      case .connecting: return ("Connecting…", .orange)
      case .needsKey: return ("Needs key", .orange)
      case .failed: return ("Offline", .red)
      case .unavailable: return ("Edge off", .gray)
      }
    }()
    return HStack(spacing: 5) {
      Circle().fill(color).frame(width: 7, height: 7)
      Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Color.primary.opacity(0.06), in: Capsule())
  }

  // MARK: - Ask

  private var askSection: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.sm) {
      if session.phase == .needsKey {
        SecureField("Edge access key", text: $keyField)
          .textFieldStyle(.roundedBorder)
          .onSubmit { session.signIn(key: keyField) }
        Button("Connect") { session.signIn(key: keyField) }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
      } else {
        HStack(spacing: OmiSpacing.sm) {
          TextField("Ask Thoth…", text: $draft)
            .textFieldStyle(.plain)
            .focused($askFocused)
            .onSubmit(ask)
          if session.asking {
            ProgressView().controlSize(.small)
          } else {
            Button(action: ask) {
              Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 20))
                .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || session.phase != .ready)
          }
        }
        if let reply = session.lastReply {
          Text(reply)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .lineLimit(6)
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        }
      }
      if case .failed(let message) = session.phase {
        Text(message).font(.system(size: 11.5)).foregroundStyle(.red)
        Button("Retry") { session.start() }
          .buttonStyle(.bordered)
          .controlSize(.small)
      }
    }
    .padding(.horizontal, OmiSpacing.md)
    .padding(.vertical, OmiSpacing.sm)
  }

  private func ask() {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    session.ask(text)
    draft = ""
  }

  // MARK: - Watch

  private var watchSection: some View {
    HStack(spacing: OmiSpacing.sm) {
      Image(systemName: "applewatch")
        .font(.system(size: 16))
        .foregroundStyle(watch.isConnected ? .primary : .secondary)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 1) {
        Text(watchLine).font(.system(size: 12.5, weight: .medium))
        if let sub = watchSubline {
          Text(sub).font(.system(size: 11)).foregroundStyle(.secondary)
        }
      }
      Spacer()
      Toggle("", isOn: Binding(
        get: { watch.enabled },
        set: { watch.setEnabled($0) }
      ))
      .toggleStyle(.switch)
      .controlSize(.mini)
      .labelsHidden()
    }
    .padding(.horizontal, OmiSpacing.md)
    .padding(.vertical, OmiSpacing.sm)
  }

  private var watchLine: String {
    switch watch.state {
    case .off: return "Watch link off"
    case .scanning: return "Searching for watch…"
    case .connecting(let name): return "Connecting to \(name)…"
    case .connected(let name): return name
    case .busy(let name): return "\(name) — held by phone"
    }
  }

  private var watchSubline: String? {
    guard watch.isConnected else {
      if case .busy = watch.state { return "Will connect when your phone lets go" }
      if case .scanning = watch.state { return "Connects automatically when free" }
      return nil
    }
    var parts: [String] = []
    if let battery = watch.battery { parts.append("\(battery)%") }
    if let firmware = watch.firmware { parts.append("fw \(firmware)") }
    if watch.imuPackets > 0 { parts.append("IMU live") }
    return parts.isEmpty ? "Connected" : parts.joined(separator: " · ")
  }

  // MARK: - Room nodes

  private var roomSection: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.xs) {
      ForEach(rooms.nodes) { node in
        HStack(spacing: OmiSpacing.sm) {
          Image(systemName: "sensor.tag.radiowaves.forward.fill")
            .font(.system(size: 14))
            .foregroundStyle(
              rooms.activeName == node.name ? Color.accentColor : .secondary)
            .frame(width: 22)
          VStack(alignment: .leading, spacing: 1) {
            Text(node.name).font(.system(size: 12.5, weight: .medium))
            Text(nodeSubtitle(node))
              .font(.system(size: 11)).foregroundStyle(.secondary)
          }
          Spacer()
          if rooms.activeName == node.name, rooms.link != .idle {
            Button("Close") { rooms.disconnect() }
              .buttonStyle(.bordered).controlSize(.mini)
          } else {
            Button("Set up") { rooms.connect(to: node); roomProvisionOpen = true }
              .buttonStyle(.borderedProminent).controlSize(.mini)
          }
        }
        .contentShape(Rectangle())
        .onTapGesture {
          guard rooms.activeName != node.name || rooms.link == .idle else { return }
          rooms.connect(to: node)
          roomProvisionOpen = true
        }
      }
      if rooms.link != .idle {
        roomLinkRow
      }
      if roomProvisionOpen, rooms.link != .idle {
        VStack(spacing: 6) {
          TextField("Wi-Fi name (SSID)", text: $roomSSID)
            .textFieldStyle(.roundedBorder)
          SecureField("Wi-Fi password", text: $roomPSK)
            .textFieldStyle(.roundedBorder)
          HStack {
            Button("Join network") {
              rooms.provision(ssid: roomSSID, psk: roomPSK)
            }
            .buttonStyle(.borderedProminent).controlSize(.small)
            .disabled(roomSSID.trimmingCharacters(in: .whitespaces).isEmpty)
            Spacer()
            Button("Skip") { roomProvisionOpen = false }
              .buttonStyle(.plain).controlSize(.small)
          }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
      }
    }
    .padding(.horizontal, OmiSpacing.md)
    .padding(.vertical, OmiSpacing.sm)
  }

  private var roomLinkRow: some View {
    HStack(spacing: 5) {
      let (label, color): (String, Color) = {
        switch rooms.link {
        case .online: return ("room online", .green)
        case .provisioning: return ("joining Wi-Fi…", .orange)
        case .connecting: return ("linking…", .orange)
        case .connected: return ("linked — ready to provision", .orange)
        case .failed(let why): return (why, .red)
        case .idle: return ("", .secondary)
        }
      }()
      Circle().fill(color).frame(width: 6, height: 6)
      Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
      Spacer()
      if let base = rooms.apiBase {
        Text(base).font(.system(size: 10)).foregroundStyle(.tertiary)
      }
    }
  }

  private func nodeSubtitle(_ node: ThothRoomNodeService.Node) -> String {
    var parts: [String] = []
    if node.unprovisioned { parts.append("unprovisioned") }
    parts.append("\(node.rssi) dBm")
    return parts.joined(separator: " · ")
  }

  // MARK: - Tasks

  private var tasksSection: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.xs) {
      HStack {
        Text("Recent tasks").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        Spacer()
        Button(action: openApp) {
          Image(systemName: "arrow.up.forward.square").font(.system(size: 12))
        }
        .buttonStyle(.plain)
        .help("Open Thoth tasks")
      }
      if session.tasks.isEmpty {
        Text(session.phase == .ready ? "No tasks yet — ask above or run one from the app."
                                     : "Tasks appear once the edge brain connects.")
          .font(.system(size: 11.5))
          .foregroundStyle(.tertiary)
          .padding(.vertical, 4)
      } else {
        ForEach(session.tasks.prefix(4)) { task in
          taskRow(task)
        }
      }
    }
    .padding(.horizontal, OmiSpacing.md)
    .padding(.vertical, OmiSpacing.sm)
  }

  private func taskRow(_ task: EdgeTimelineClient.LocalTask) -> some View {
    HStack(spacing: OmiSpacing.sm) {
      Image(systemName: Self.taskIcon(task.state))
        .font(.system(size: 11))
        .foregroundStyle(Self.taskColor(task.state))
        .frame(width: 16)
      Text(task.prompt)
        .font(.system(size: 12))
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer()
      Text(Self.relative(task.created))
        .font(.system(size: 10.5))
        .foregroundStyle(.tertiary)
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: openApp)
    .help(task.prompt)
  }

  static func taskIcon(_ state: String) -> String {
    switch state {
    case "done": return "checkmark.circle.fill"
    case "failed": return "exclamationmark.circle.fill"
    case "running": return "arrow.triangle.2.circlepath"
    default: return "clock"
    }
  }

  static func taskColor(_ state: String) -> Color {
    switch state {
    case "done": return .green
    case "failed": return .red
    case "running": return .accentColor
    default: return .secondary
    }
  }

  static func relative(_ date: Date) -> String {
    let age = Date().timeIntervalSince(date)
    if age < 60 { return "now" }
    if age < 3600 { return "\(Int(age / 60))m" }
    if age < 86400 { return "\(Int(age / 3600))h" }
    return "\(Int(age / 86400))d"
  }

  // MARK: - Footer

  private var footer: some View {
    HStack(spacing: OmiSpacing.md) {
      Button("Open Thoth", action: openApp)
        .buttonStyle(.plain)
        .font(.system(size: 11.5))
      Spacer()
      Button(action: openSettings) {
        Image(systemName: "gearshape").font(.system(size: 12))
      }
      .buttonStyle(.plain)
      .help("Settings")
      Button {
        NSApp.terminate(nil)
      } label: {
        Image(systemName: "power").font(.system(size: 12))
      }
      .buttonStyle(.plain)
      .help("Quit")
    }
    .foregroundStyle(.secondary)
    .padding(.horizontal, OmiSpacing.md)
    .padding(.vertical, OmiSpacing.sm)
  }
}
