import Foundation
import OmiTheme
import SwiftUI

enum EdgeDesktopProfile {
  static var endpoint: String? {
    guard AppBuild.isNamedDevelopmentBundle else { return nil }
    BundleEnvironment.loadIfNeeded()
    guard let raw = getenv("THOTH_EDGE_URL") else { return nil }
    return String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// The explicit Edge development profile reads and writes the server-owned
/// primary chat stream shared with other Edge clients.
struct EdgeTimelineHome: View {
  private struct TimelineQuery: Equatable {
    let token: String
    let minutes: Int
    let end: Date?
  }

  enum SidePane { case chat, tasks, files }

  let client: EdgeTimelineClient?
  @StateObject private var fleet = EdgeFleetBridge()
  @ObservedObject private var watch = ThothWatchService.shared
  @ObservedObject private var rooms = ThothRoomNodeService.shared
  @State private var accessKey = ""
  @State private var token = ""
  @State private var connecting = false
  @State private var failure: String?
  @State private var snapshot: EdgeTimelineClient.Timeline?
  @State private var selected: Date?
  @State private var rangeStart: Date?
  @State private var minutes = 60
  @State private var end: Date?
  @State private var sidePane: SidePane?
  @State private var attachSelection = false
  @State private var linkedTask: String?
  @State private var taskInbox = "mine"
  private func inbox(_ task: EdgeTimelineClient.ThothTask) -> String {
    if task.source == "city" || task.template == "city.policy" { return "city" }
    return ["agent-eval", "verification", "owner-check"].contains(task.source ?? "") ? "history" : "mine"
  }
  @State private var chatMessages: [EdgeTimelineClient.ChatMessage] = []
  @State private var draft = ""
  @State private var sending = false
  @State private var chatError: String?
  @State private var tasks: [EdgeTimelineClient.LocalTask] = []
  @State private var tasksError: String?
  @State private var selectedTaskID: String?
  @State private var taskResult: String?
  @State private var taskPrompt = ""
  @State private var taskInputName = ""
  @State private var taskInputEndpoint = ""
  @State private var fileEndpoints: [EdgeTimelineClient.FileEndpoint] = []
  @State private var taskInputs: [EdgeTimelineClient.LocalTask.Input] = []
  @State private var runningTask = false
  @State private var edgeTasks: [EdgeTimelineClient.ThothTask] = []
  @State private var expandedEdgeTask: String?
  @State private var paramEdits: [String: [String: String]] = [:]
  @State private var stepAnswers: [String: String] = [:]
  @State private var chatReply: String?
  @State private var filesEndpointName = ""
  @State private var filesPath = "/"
  @State private var filesEntries: [EdgeTimelineClient.FileEntry] = []
  @State private var filesLoading = false
  @State private var filesError: String?
  @State private var previewName: String?
  @State private var reportConfig: EdgeTimelineClient.ReportConfig?
  @State private var showReportSettings = false
  @State private var previewData: Data?
  @State private var showConnections = false
  @State private var showDevices = false
  @AppStorage("thoth.sshDecision") private var sshDecision = ""
  @State private var askSSH = false
  @State private var settingUpSSH = false
  @State private var sshStatus = ""
  @State private var showDetails = false

  init(endpoint: String) {
    client = EdgeTimelineClient(endpoint: endpoint)
  }

  private var selectedMinute: EdgeTimelineClient.Timeline.Minute? {
    snapshot?.minutes.first(where: { $0.minute == selected })
  }

  private var selection: DateInterval? {
    guard let minute = selectedMinute else { return nil }
    let anchor = rangeStart ?? minute.minute
    return DateInterval(start: min(anchor, minute.minute), end: max(anchor, minute.minute).addingTimeInterval(60))
  }

  private var visibleReport: EdgeTimelineClient.Timeline.Report? {
    guard let reports = snapshot?.reports else { return nil }
    if let selected, let report = reports.first(where: { $0.start <= selected && selected < $0.end }) {
      return report
    }
    return reports.first(where: { $0.status == "completed" }) ?? reports.first
  }

  private var query: TimelineQuery {
    TimelineQuery(token: token, minutes: minutes, end: end)
  }

  var body: some View {
    Group {
      if client == nil {
        ContentUnavailableView("Invalid Edge Brain URL", systemImage: "network.slash",
          description: Text("Configure HTTPS or an SSH-forwarded localhost URL."))
      } else if token.isEmpty {
        signIn
      } else {
        VStack(spacing: 0) {
          pageBar
          Group {
            switch sidePane {
            case nil: timelinePane
            case .chat: chatPane
            case .tasks: tasksPane
            case .files: filesPane
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .sheet(isPresented: $showConnections) {
          if let client { ThothConnections(client:client,token:token) }
        }
        .sheet(isPresented: $showDevices) { devicesSheet }
      }
    }
    .padding(.top, OmiSpacing.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Ink.surface)
    .onAppear { publishEdgeSnapshot() }
    .onChange(of: token.isEmpty) { publishEdgeSnapshot() }
    .onChange(of: sidePane) { publishEdgeSnapshot() }
    .alert("Allow remote tasks on this Mac?", isPresented: $askSSH) {
      Button("Enable Remote Login") { sshDecision = "allow"; configureSSH() }
      Button("Not now", role: .cancel) { sshDecision = "later" }
    } message: {
      Text("Thothcraft will enable macOS Remote Login and authorize the paired Brain key for this account. macOS may ask for administrator permission.")
    }
    .task(id: query) {
      let current = query
      guard !current.token.isEmpty else { return }
      repeat {
        await refreshTimeline(current)
        guard current.end == nil else { return }
        try? await Task.sleep(for: .seconds(5))
      } while !Task.isCancelled
    }
    .task(id: token) {
      guard !token.isEmpty else { return }
      let owner = token
      if sshDecision.isEmpty { askSSH = true }
      else if sshDecision == "allow" { configureSSH() }
      while !Task.isCancelled, token == owner {
        if sidePane != .tasks { await reloadTasks(owner) }
        try? await Task.sleep(for: .seconds(15))
      }
    }
    .onChange(of: fleet.necklaceStreaming, initial: true) { _, live in
      ThothPresenceSignals.shared.listening = live
    }
    .task(id: sidePane == .chat && !token.isEmpty) {
      guard sidePane == .chat, !token.isEmpty else { return }
      let owner = token
      repeat {
        await reloadMessages(owner)
        try? await Task.sleep(for: .seconds(5))
      } while !Task.isCancelled && sidePane == .chat && token == owner
    }
    .task(id: sidePane == .tasks && !token.isEmpty) {
      guard sidePane == .tasks, !token.isEmpty else { return }
      let owner = token
      repeat {
        await reloadTasks(owner)
        try? await Task.sleep(for: .seconds(5))
      } while !Task.isCancelled && sidePane == .tasks && token == owner
    }
    .task(id: sidePane == .files && !token.isEmpty) {
      guard sidePane == .files, !token.isEmpty else { return }
      await loadFileEndpoints(token)
      if let ep = selectedFilesEndpoint { await browse(ep, path: filesPath) }
    }
    .task(id: showReportSettings) {
      guard showReportSettings, !token.isEmpty else { return }
      reportConfig = try? await client?.reportConfig(token: token)
    }
    .onEscapeKey(priority: .content) {
      guard sidePane != nil else { return false }
      sidePane = nil
      return true
    }
    .task {
      // Seeded deployments (THOTH_EDGE_ACCESS_KEY in the bundle env) sign in
      // without showing the access-key screen. The brain can briefly be
      // unreachable at launch (restart, network not up yet), so keep
      // retrying while this view is alive instead of stranding the app on
      // the key field.
      guard token.isEmpty, accessKey.isEmpty,
        let seeded = getenv("THOTH_EDGE_ACCESS_KEY")
      else { return }
      accessKey = String(cString: seeded).trimmingCharacters(in: .whitespacesAndNewlines)
      while token.isEmpty, !accessKey.isEmpty, !Task.isCancelled {
        connect()
        try? await Task.sleep(for: .seconds(15))
      }
    }
  }

  private var needsOwner: [EdgeTimelineClient.ThothTask] {
    edgeTasks.filter { $0.status == "pending_approval" || $0.status == "waiting" }
  }

  /// Two primary pages; devices, files, live screen and settings are secondary.
  private var pageBar: some View {
    HStack(spacing: OmiSpacing.md) {
      if let logoURL = Bundle.resourceBundle.url(forResource: "thoth-mark", withExtension: "png"),
        let mark = NSImage(contentsOf: logoURL)
      {
        Image(nsImage: mark).resizable().aspectRatio(contentMode: .fit).frame(width: 18, height: 18)
      }
      Button { showDevices = true } label: {
        Label("Devices", systemImage: "desktopcomputer")
      }
      .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
      Picker("Page", selection: Binding(
        get: { sidePane == .tasks ? .tasks : nil },
        set: { next in OmiMotion.withGated(.easeInOut(duration: 0.15)) { sidePane = next } }
      )) {
        Text("Timeline").tag(SidePane?.none)
        Text("Tasks").tag(SidePane?.some(.tasks))
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      Spacer()
      attention
      Button { sidePane = sidePane == .chat ? nil : .chat } label: {
        Label(sidePane == .chat ? "Close Thoth" : "Ask Thoth", systemImage: "bubble.left")
      }
      .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
      Menu {
        Button("Files") { sidePane = .files }
        if ThothVncConfig.frameURL != nil {
          Button("Live screen") { _ = ThothVncWindowController.shared.show() }
        }
        Button("Integrations…") { showConnections = true }
        Button("Report settings…") { sidePane = nil; showDetails = true; showReportSettings = true }
        Divider()
        Button("Disconnect", action: disconnect)
      } label: {
        Image(systemName: "gearshape")
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .accessibilityLabel("Settings")
    }
    .padding(.horizontal, OmiSpacing.lg)
    .padding(.vertical, OmiSpacing.sm)
    .accessibilityIdentifier("edge-page-bar")
  }

  /// Only what requires the owner: approvals, a dead link, live recording.
  @ViewBuilder private var attention: some View {
    HStack(spacing: OmiSpacing.sm) {
      if let failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.errorRed)
      }
      if fleet.necklaceStreaming {
        Label("Recording", systemImage: "waveform").foregroundStyle(Ink.errorRed)
      }
      if !needsOwner.isEmpty {
        Button {
          sidePane = .tasks
        } label: {
          Label(needsOwner.count == 1 ? "1 needs you" : "\(needsOwner.count) need you",
                systemImage: "hand.raised")
        }
        .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
      }
    }
    .scaledFont(size: OmiType.caption)
    .lineLimit(1)
  }

  private func configureSSH() {
    guard let client, !token.isEmpty, !settingUpSSH else { return }
    let owner = token
    settingUpSSH = true
    sshStatus = "Verifying Remote Login…"
    Task {
      defer { settingUpSSH = false }
      do {
        try await client.provisionSSH(token: owner)
        if token == owner { sshStatus = "Verified by your Edge Brain" }
      } catch {
        if token == owner { sshStatus = "Remote Login unavailable. Check System Settings → General → Sharing, then retry." }
      }
    }
  }

  private var devicesSheet: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Devices").inkStyle(.firstTitle)
        Spacer()
        DismissButton { showDevices = false }
      }
      fleetBar
      Divider()
      Text("Wearable connections").font(.headline)
      Text("Your phone connects by default. Enable a device here to use it on this Mac when it becomes available.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Toggle("Connect watch to this Mac", isOn: Binding(get: { fleet.hostWatch }, set: { fleet.setHostWatch($0) }))
      Toggle("Connect and transcribe necklace audio on this Mac", isOn: Binding(get: { fleet.hostNecklace }, set: { fleet.setHostNecklace($0) }))
      Divider()
      Text("Remote tasks on this Mac")
      if !sshStatus.isEmpty { Text(sshStatus).font(.caption) }
      Button(sshDecision == "allow" ? "Verify connection" : "Set up Remote Login") {
        if sshDecision == "allow" { configureSSH() } else { askSSH = true }
      }.disabled(settingUpSSH)
    }
    .padding(OmiSpacing.lg)
    .frame(minWidth: 460)
  }

  private var fleetBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: OmiSpacing.md) {
        if let logoURL = Bundle.resourceBundle.url(forResource: "thoth-mark", withExtension: "png"),
          let mark = NSImage(contentsOf: logoURL)
        {
          Image(nsImage: mark)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 18, height: 18)
            .accessibilityLabel("Thothcraft")
        }
        ForEach(fleet.fleet(brainConnected: !token.isEmpty && failure == nil)) { member in
          HStack(spacing: OmiSpacing.xs) {
            Circle()
              .fill(member.isOnline ? Ink.listeningGreen : Ink.secondary)
              .frame(width: 7, height: 7)
            Image(systemName: member.role.icon)
            Text(member.role.label)
            if let detail = member.detail {
              Text(detail).inkStyle(.prose, color: Ink.secondary)
            }
          }
          .scaledFont(size: OmiType.caption)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(member.role.label) \(member.isOnline ? "online" : "offline")")
        }
        if !rooms.nodes.isEmpty || rooms.link != .idle {
          HStack(spacing: OmiSpacing.xs) {
            Circle()
              .fill(rooms.link == .online ? Ink.listeningGreen : Ink.secondary)
              .frame(width: 7, height: 7)
            Image(systemName: "sensor.tag.radiowaves.forward.fill")
            Text("Room")
            Text(rooms.detailLabel).inkStyle(.prose, color: Ink.secondary)
          }
          .scaledFont(size: OmiType.caption)
        }
        if fleet.necklaceStreaming {
          Text("recording").inkStyle(.prose, color: Ink.errorRed)
        }
      }
      .padding(.horizontal, OmiSpacing.lg)
      .padding(.vertical, OmiSpacing.sm)
    }
    .accessibilityIdentifier("edge-fleet-bar")
  }

  private var signIn: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      if let logoURL = Bundle.resourceBundle.url(forResource: "thoth-mark", withExtension: "png"),
        let mark = NSImage(contentsOf: logoURL)
      {
        Image(nsImage: mark)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(width: 44, height: 44)
      }
      Text("Connect to Edge Brain").inkStyle(.firstTitle)
      SecureField("Edge access key", text: $accessKey).onSubmit(connect)
      if let failure { Text(failure).foregroundStyle(Ink.errorRed) }
      Button(connecting ? "Connecting…" : "Connect", action: connect)
        .buttonStyle(OmiButtonStyle())
        .disabled(accessKey.isEmpty || connecting)
    }
    .frame(width: 315)
  }

  private var timelinePane: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: OmiSpacing.lg) {
        Text(end == nil ? "Today" : OmiDateFormat.timestamp(end ?? Date())).inkStyle(.firstTitle)
        if let snapshot {
          todayList(snapshot)
        } else {
          Text("Connecting…").inkStyle(.prose, color: Ink.secondary)
        }
        DisclosureGroup("Details", isExpanded: $showDetails) {
        VStack(alignment: .leading, spacing: OmiSpacing.lg) {
        HStack {
          Button("Earlier") { end = (end ?? Date()).addingTimeInterval(-Double(minutes * 60)) }
          Button("Later") {
            if let end {
              let next = end.addingTimeInterval(Double(minutes * 60))
              self.end = next < Date() ? next : nil
            }
          }
          .disabled(end == nil)
          DatePicker("End", selection: Binding(get: { end ?? Date() }, set: { end = $0 }), in: ...Date())
            .labelsHidden()
          Picker("Window", selection: $minutes) {
            Text("15 min").tag(15)
            Text("30 min").tag(30)
            Text("1 hour").tag(60)
            Text("2 hours").tag(120)
          }
          .fixedSize()
          Button("Live") { end = nil }
            .disabled(end == nil)
        }
        .buttonStyle(OmiButtonStyle(.secondary, size: .compact))

        if let snapshot {
          minuteGrid(snapshot)
          if snapshot.truncated {
            Text("Some observations are omitted. Choose a shorter window to see more.")
              .inkStyle(.prose, color: Ink.secondary)
          }
        }
        if let minute = selectedMinute {
          minuteDetails(minute)
        }
        contextReport
        }
        .padding(.top, OmiSpacing.sm)
        }
        .inkStyle(.prose, color: Ink.secondary)
      }
      .padding(OmiSpacing.lg)
    }
    .accessibilityIdentifier("edge-timeline-home")
  }

  private func todayList(_ snapshot: EdgeTimelineClient.Timeline) -> some View {
    let entries = EdgeTimelineLanes.digest(snapshot.minutes.map { minute in
      (minute: minute.minute, observations: minute.observations.map { (kind: $0.kind, label: $0.label) })
    })
    return VStack(alignment: .leading, spacing: OmiSpacing.sm) {
      if entries.isEmpty {
        Text("Nothing notable yet").inkStyle(.prose, color: Ink.secondary)
      }
      ForEach(entries.indices, id: \.self) { index in
        let entry = entries[index]
        Button {
          selected = entry.time
          showDetails = true
        } label: {
          HStack(alignment: .firstTextBaseline, spacing: OmiSpacing.md) {
            Text(OmiDateFormat.time(entry.time)).monospacedDigit().lineLimit(1).fixedSize()
              .inkStyle(.prose, color: Ink.secondary).frame(minWidth: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.category).scaledFont(size: OmiType.caption).foregroundStyle(Ink.secondary)
              Text(entry.label).lineLimit(2)
            }
          }
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func minuteGrid(_ snapshot: EdgeTimelineClient.Timeline) -> some View {
    let timeline = Array(snapshot.minutes.reversed())
    let lanes = EdgeTimelineLanes.rows(timeline.flatMap { minute in
      minute.observations.map { (kind: $0.kind, device: $0.device) }
    })
    let laneWidth: CGFloat = 82
    let cellWidth: CGFloat = 46
    let reportStarts = Set(snapshot.reports.map(\.start))
    return ScrollViewReader { scroll in
      ScrollView(.horizontal) {
        Grid(alignment: .leading, horizontalSpacing: OmiSpacing.xs, verticalSpacing: OmiSpacing.xs) {
          GridRow {
            Text("Time").frame(width: laneWidth, alignment: .leading)
            ForEach(timeline) { minute in
              Button {
                selected = minute.minute
              } label: {
                VStack(spacing: 2) {
                  Text(OmiDateFormat.time(minute.minute))
                    .lineLimit(1).minimumScaleFactor(0.75)
                  if minute.minute == timeline.first?.minute && end == nil {
                    Circle().fill(Ink.accent).frame(width: 4, height: 4)
                  }
                }
                .frame(width: cellWidth, height: 28)
                .background(minute.minute == selected ? Ink.accent.opacity(0.14) : Color.clear, in: Capsule())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("\(OmiDateFormat.timestamp(minute.minute)), \(minute.status)")
              .accessibilityAddTraits(minute.minute == selected ? .isSelected : [])
              .id(minute.id)
            }
          }
          GridRow {
            Text("Reports").frame(width: laneWidth, alignment: .leading)
            ForEach(timeline) { minute in
              if reportStarts.contains(minute.minute) {
                Button {
                  selected = minute.minute
                } label: {
                  Image(systemName: "doc.text").frame(width: cellWidth, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Report at \(OmiDateFormat.timestamp(minute.minute))")
              } else {
                Color.clear.frame(width: cellWidth, height: 22)
              }
            }
          }
          ForEach(lanes, id: \.self) { lane in
            GridRow {
              HStack(spacing: OmiSpacing.xs) {
                Circle().fill(laneColor(lane)).frame(width: 5, height: 5)
                Text(lane)
                  .lineLimit(1)
              }
              .frame(width: laneWidth, alignment: .leading)
              ForEach(timeline) { minute in
                let hits = minute.observations.filter {
                  EdgeTimelineLanes.row(kind: $0.kind, device: $0.device) == lane
                }
                let empty =
                  hits.contains { EdgeTimelineLanes.occupied(kind: $0.kind, label: $0.label) == false }
                  && !hits.contains { EdgeTimelineLanes.occupied(kind: $0.kind, label: $0.label) == true }
                Button {
                  if !hits.isEmpty { selected = minute.minute }
                } label: {
                  Capsule()
                    .fill(hits.isEmpty ? Ink.wash : empty ? laneColor(lane).opacity(0.3) : laneColor(lane))
                    .frame(width: cellWidth, height: 5)
                }
                .buttonStyle(.plain)
                .disabled(hits.isEmpty)
                .accessibilityLabel("\(lane) at \(OmiDateFormat.timestamp(minute.minute))")
              }
            }
          }
        }
        .scaledFont(size: OmiType.caption)
        .padding(.vertical, OmiSpacing.sm)
      }
      .onChange(of: selected, initial: true) { _, date in
        if let date { scroll.scrollTo(date, anchor: .center) }
      }
    }
  }

  private func minuteDetails(_ minute: EdgeTimelineClient.Timeline.Minute) -> some View {
    VStack(alignment: .leading, spacing: OmiSpacing.sm) {
      HStack {
        Text(OmiDateFormat.timestamp(minute.minute)).inkStyle(.firstTitle)
        Spacer()
        Button(rangeStart == nil ? "Start Range Here" : "Clear Range") {
          rangeStart = rangeStart == nil ? minute.minute : nil
        }
        .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        Button("Use in Chat") {
          attachSelection = true
          OmiMotion.withGated(.easeInOut(duration: 0.2)) { sidePane = .chat }
        }
        .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
      }
      if minute.observations.isEmpty {
        Text(minute.status == "missing" ? "No observations" : "No observations available")
          .inkStyle(.prose, color: Ink.secondary)
      }
      ForEach(minute.observations, id: \.displayID) { item in
        VStack(alignment: .leading, spacing: OmiSpacing.xs) {
          Text(item.label).textSelection(.enabled)
          if let stats = EdgeTimelineLanes.stats(item.detail) {
            Grid(alignment: .leading, horizontalSpacing: OmiSpacing.md, verticalSpacing: 2) {
              ForEach(stats.indices, id: \.self) { index in
                GridRow {
                  Text(stats[index].key).inkStyle(.prose, color: Ink.secondary)
                  Text(stats[index].value).monospacedDigit().textSelection(.enabled)
                }
              }
            }
          } else if let detail = item.detail, !detail.isEmpty {
            Text(detail).textSelection(.enabled).inkStyle(.prose, color: Ink.secondary)
          }
          Text("\(item.device) · \(item.kind)" + (item.confidence.map {
            " · \($0.formatted(.percent.precision(.fractionLength(0)))) confidence"
          } ?? ""))
          .inkStyle(.prose, color: Ink.secondary)
        }
      }
    }
  }

  private var contextReport: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.sm) {
      HStack {
        Text("Context Report").inkStyle(.firstTitle)
        Spacer()
        Button {
          showReportSettings.toggle()
        } label: {
          Image(systemName: "gearshape")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Report template settings")
        .popover(isPresented: $showReportSettings) { reportSettings }
      }
      if let report = visibleReport {
        Text("\(OmiDateFormat.timestamp(report.start)) · \(report.status.capitalized)")
          .inkStyle(.prose, color: Ink.secondary)
        if let summary = report.summary { Text(summary).textSelection(.enabled) }
      } else {
        Text("No reports in this window").inkStyle(.prose, color: Ink.secondary)
      }
    }
  }

  /// The report template the edge agent fills: which context fields to cover
  /// and how often. Stored per-owner on the brain (`report-config`).
  private var reportSettings: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.sm) {
      Text("Report template").inkStyle(.firstTitle)
      if let config = reportConfig {
        Picker("Every", selection: Binding(
          get: { config.intervalMinutes },
          set: { saveReportConfig(interval: $0, fields: nil) }
        )) {
          ForEach([10, 15, 30, 60, 360, 720, 1440], id: \.self) { minutes in
            Text(minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr").tag(minutes)
          }
        }
        .fixedSize()
        Text("Fields").inkStyle(.prose, color: Ink.secondary)
        ForEach(Array(config.catalog.keys.sorted()), id: \.self) { field in
          Toggle(config.catalog[field] ?? field, isOn: Binding(
            get: { config.fields.contains(field) },
            set: { on in
              var next = config.fields
              if on, !next.contains(field) { next.append(field) }
              if !on { next.removeAll { $0 == field } }
              saveReportConfig(interval: nil, fields: next)
            }
          ))
          .toggleStyle(OmiToggleStyle())
        }
        Toggle("Cross-context insights", isOn: Binding(
          get: { config.fields.contains("insights") },
          set: { on in
            var next = config.fields
            if on, !next.contains("insights") { next.append("insights") }
            if !on { next.removeAll { $0 == "insights" } }
            saveReportConfig(interval: nil, fields: next)
          }
        ))
        .toggleStyle(OmiToggleStyle())
      } else {
        Text("Loading template…").inkStyle(.prose, color: Ink.secondary)
      }
    }
    .padding(OmiSpacing.lg)
    .frame(width: 340)
  }

  private func saveReportConfig(interval: Int?, fields: [String]?) {
    let owner = token
    Task {
      guard let updated = try? await client?.putReportConfig(
        token: owner, intervalMinutes: interval, fields: fields)
      else { return }
      if token == owner { reportConfig = updated }
    }
  }

  private var chatPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Chat").inkStyle(.firstTitle)
        Spacer()
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: OmiSpacing.sm) {
          ForEach(chatMessages) { message in
            chatBubble(message)
            if let id = message.taskId {
              Button("Open task") { linkedTask = id; sidePane = .tasks }
                .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, OmiSpacing.xs)
      }
      if let selection {
        Toggle(
          "Use \(OmiDateFormat.range(selection.start, selection.end))",
          isOn: $attachSelection
        )
        .toggleStyle(OmiToggleStyle())
      }
      if let chatError { Text(chatError).foregroundStyle(Ink.errorRed) }
      if sending {
        HStack(spacing: OmiSpacing.xs) {
          ProgressView().controlSize(.small)
          Text("Thoth is thinking…").inkStyle(.prose, color: Ink.secondary)
        }
      }
      HStack {
        TextField("Ask Edge Brain", text: $draft).onSubmit(send)
        Button(sending ? "Working…" : "Send", action: send)
          .buttonStyle(OmiButtonStyle(.primary, size: .compact))
          .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(OmiSpacing.lg)
    .accessibilityIdentifier("edge-timeline-chat")
  }

  private func chatBubble(_ message: EdgeTimelineClient.ChatMessage) -> some View {
    let isUser = message.sender == "human"
    return HStack {
      if isUser { Spacer(minLength: 32) }
      VStack(alignment: .leading, spacing: 2) {
        Text(isUser ? "You" : "Thoth")
          .scaledFont(size: OmiType.caption)
          .foregroundStyle(Ink.secondary)
        Text(message.text)
          .textSelection(.enabled)
          .padding(.horizontal, OmiSpacing.sm)
          .padding(.vertical, OmiSpacing.xs)
          .background(
            isUser ? Ink.accent.opacity(0.14) : Ink.rowFill,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      }
      if !isUser { Spacer(minLength: 32) }
    }
  }

  private var tasksPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Tasks").inkStyle(.firstTitle)
        Spacer()
      }
      VStack(alignment: .leading, spacing: OmiSpacing.sm) {
        TextField("Ask the Edge agent to do something", text: $taskPrompt)
          .onSubmit(runTask)
        if !taskInputs.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OmiSpacing.xs) {
              ForEach(Array(taskInputs.enumerated()), id: \.offset) { index, input in
                HStack(spacing: 4) {
                  Image(systemName: "paperclip")
                  Text(input.endpoint.map { "\($0):\(input.name)" } ?? input.name)
                    .lineLimit(1)
                  Button {
                    taskInputs.remove(at: index)
                  } label: {
                    Image(systemName: "xmark")
                  }
                  .buttonStyle(.plain)
                }
                .scaledFont(size: OmiType.caption)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Ink.rowFill, in: Capsule())
              }
            }
          }
        }
        HStack {
          TextField("Input file (optional)", text: $taskInputName)
          if !fileEndpoints.isEmpty {
            Picker("From", selection: $taskInputEndpoint) {
              Text("Brain disk").tag("")
              ForEach(fileEndpoints) { endpoint in
                Text(endpoint.label ?? endpoint.name).tag(endpoint.name)
              }
            }
            .fixedSize()
          }
          Button("Add") {
            let name = taskInputName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            taskInputs.append(.init(
              name: name, endpoint: taskInputEndpoint.isEmpty ? nil : taskInputEndpoint))
            taskInputName = ""
          }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          .disabled(taskInputName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        HStack(spacing: OmiSpacing.sm) {
          Button(runningTask ? "Starting…" : "Run Task", action: runTask)
            .buttonStyle(OmiButtonStyle(.primary, size: .compact))
            .disabled(
              runningTask || taskPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          if runningTask {
            ProgressView().controlSize(.small)
          }
        }
      }
      .padding(OmiSpacing.sm)
      .background(Ink.rowFill, in: RoundedRectangle(cornerRadius: 10))
      if let chatReply, !chatReply.isEmpty {
        Text(chatReply)
          .inkStyle(.prose, color: Ink.secondary)
          .textSelection(.enabled)
      }
      if let tasksError { Text(tasksError).foregroundStyle(Ink.errorRed) }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: OmiSpacing.sm) {
          if let id = linkedTask {
            Button("All tasks") { linkedTask = nil }
            if !edgeTasks.contains(where: { $0.id == id }) {
              Text("This task is outside the recent queue.")
            }
          }
          if linkedTask == nil {
            Picker("Task list", selection: $taskInbox) {
              Text("Mine").tag("mine")
              Text("Minecraft").tag("city")
              Text("History").tag("history")
            }.pickerStyle(.segmented)
          }
          ForEach(edgeTasks.filter { linkedTask != nil ? $0.id == linkedTask : inbox($0) == taskInbox }) { task in
            if linkedTask != nil {
              edgeTaskCard(task)
            } else {
              Button { linkedTask = task.id } label: {
                HStack {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(task.title).font(.headline).lineLimit(2)
                    Text(task.status.replacingOccurrences(of: "_", with: " ").capitalized)
                      .font(.caption).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle()).padding(.vertical, 6)
              }.buttonStyle(.plain)
              Divider()
            }
          }
          ForEach(linkedTask == nil && taskInbox == "history" ? tasks : []) { task in
            taskCard(task)
          }
        }
      }
    }
    .padding(OmiSpacing.lg)
    .accessibilityIdentifier("edge-timeline-tasks")
  }

  private func taskCard(_ task: EdgeTimelineClient.LocalTask) -> some View {
    let open = selectedTaskID == task.id
    return VStack(alignment: .leading, spacing: OmiSpacing.xs) {
      HStack(spacing: OmiSpacing.xs) {
        taskStateBadge(task.state)
        Text(Self.relativeAge(task.created))
          .inkStyle(.prose, color: Ink.secondary)
        Spacer()
        if let model = task.model, !model.isEmpty {
          Text(model).inkStyle(.prose, color: Ink.secondary)
        }
      }
      Text(task.prompt).lineLimit(open ? 10 : 3).textSelection(.enabled)
      if open {
        if task.state == "failed" {
          Button("Run again") {
            taskPrompt = task.prompt
            runTask()
          }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        }
        if !task.files.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OmiSpacing.xs) {
              ForEach(task.files, id: \.self) { name in
                Button {
                  loadTaskFile(task, name: name)
                } label: {
                  Label(name, systemImage: "doc.text")
                    .lineLimit(1)
                }
                .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
              }
            }
          }
        }
        if let taskResult {
          Divider()
          ScrollView {
            Text(taskResult)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 320)
        }
      } else if !task.files.isEmpty {
        Text("\(task.files.count) file\(task.files.count == 1 ? "" : "s")")
          .inkStyle(.prose, color: Ink.secondary)
      }
    }
    .padding(OmiSpacing.sm)
    .background(Ink.rowFill, in: RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
    .onTapGesture {
      if open {
        selectedTaskID = nil
        taskResult = nil
      } else {
        loadTaskResult(task)
      }
    }
  }

  private var selectedFilesEndpoint: EdgeTimelineClient.FileEndpoint? {
    fileEndpoints.first(where: { $0.name == filesEndpointName }) ?? fileEndpoints.first
  }

  private var filesPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Files").inkStyle(.firstTitle)
        Spacer()
      }
      if fileEndpoints.isEmpty {
        Text(filesError ?? "No device file servers published yet.")
          .inkStyle(.prose, color: Ink.secondary)
      } else {
        Picker("Device", selection: Binding(
          get: { filesEndpointName.isEmpty ? (fileEndpoints.first?.name ?? "") : filesEndpointName },
          set: { name in
            filesEndpointName = name
            filesPath = "/"
            filesEntries = []
            previewName = nil
            previewData = nil
            if let endpoint = selectedFilesEndpoint {
              Task { await browse(endpoint, path: "/") }
            }
          }
        )) {
          ForEach(fileEndpoints) { endpoint in
            Text(endpoint.label ?? endpoint.name).tag(endpoint.name)
          }
        }
        .fixedSize()
        HStack {
          Button { Task { await goUp() } } label: { Image(systemName: "arrow.up") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
            .disabled(filesPath.isEmpty || filesPath == "/")
          TextField("/", text: $filesPath).onSubmit(reloadDir)
          Button("Go", action: reloadDir)
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        }
        if let filesError { Text(filesError).foregroundStyle(Ink.errorRed) }
        if filesLoading { ProgressView().controlSize(.small) }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(filesEntries) { entry in
              fileRow(entry)
            }
          }
        }
        .frame(maxHeight: .infinity)
        if let previewName {
          Divider()
          VStack(alignment: .leading, spacing: OmiSpacing.xs) {
            HStack {
              Text(previewName).lineLimit(1)
              Spacer()
              Button("Open", action: openPreview)
                .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
              Button("Use as task input", action: addPreviewToTask)
                .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
            }
            ScrollView {
              Text(previewText).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 200)
          }
        }
      }
    }
    .padding(OmiSpacing.lg)
    .accessibilityIdentifier("edge-timeline-files")
  }

  private func fileRow(_ entry: EdgeTimelineClient.FileEntry) -> some View {
    Button {
      guard let endpoint = selectedFilesEndpoint else { return }
      let full = joinPath(filesPath, entry.name)
      if entry.dir {
        Task { await browse(endpoint, path: full) }
      } else {
        Task { await preview(endpoint, path: full, name: entry.name) }
      }
    } label: {
      HStack(spacing: OmiSpacing.xs) {
        Image(systemName: entry.dir ? "folder" : "doc")
        Text(entry.name).lineLimit(1)
        Spacer()
        if !entry.dir, let size = entry.size {
          Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            .inkStyle(.prose, color: Ink.secondary)
        }
      }
      .padding(.vertical, 4)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func joinPath(_ base: String, _ name: String) -> String {
    let root = base.hasSuffix("/") ? String(base.dropLast()) : base
    return (root.isEmpty ? "" : root) + "/" + name
  }

  private func parentPath(_ path: String) -> String {
    var trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    guard let slash = trimmed.lastIndex(of: "/"), slash > trimmed.startIndex else { return "/" }
    trimmed = String(trimmed[..<slash])
    return trimmed
  }

  private func loadFileEndpoints(_ ownerToken: String) async {
    guard let client else { return }
    let eps = (try? await client.fileEndpoints(token: ownerToken)) ?? []
    if !Task.isCancelled, token == ownerToken {
      fileEndpoints = eps
      if filesEndpointName.isEmpty { filesEndpointName = eps.first?.name ?? "" }
    }
  }

  private func browse(_ endpoint: EdgeTimelineClient.FileEndpoint, path: String) async {
    guard let client else { return }
    filesLoading = true
    do {
      let entries = try await client.listDir(endpoint: endpoint, path: path)
      if !Task.isCancelled {
        filesEntries = entries.sorted { ($0.dir ? 0 : 1, $0.name) < ($1.dir ? 0 : 1, $1.name) }
        filesPath = path
        filesError = nil
        previewName = nil
        previewData = nil
      }
    } catch {
      if !Task.isCancelled { filesError = "This device is unreachable right now." }
    }
    if !Task.isCancelled { filesLoading = false }
  }

  private func reloadDir() {
    guard let endpoint = selectedFilesEndpoint else { return }
    let path = filesPath.isEmpty ? "/" : filesPath
    Task { await browse(endpoint, path: path) }
  }

  private func goUp() async {
    guard let endpoint = selectedFilesEndpoint else { return }
    await browse(endpoint, path: parentPath(filesPath))
  }

  private var previewText: String {
    guard let data = previewData else { return "" }
    // Binary payloads (PDFs, images) get a size notice instead of mojibake.
    if data.prefix(4096).contains(0) {
      return "Binary file — \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)). Use Open to view it."
    }
    return String(decoding: data, as: UTF8.self)
  }

  private func preview(_ endpoint: EdgeTimelineClient.FileEndpoint, path: String, name: String) async {
    guard let client else { return }
    filesLoading = true
    do {
      let data = try await client.fileData(endpoint: endpoint, path: path)
      if !Task.isCancelled {
        previewName = path
        previewData = data
        filesError = nil
      }
    } catch {
      if !Task.isCancelled { filesError = "Could not read \(name)." }
    }
    if !Task.isCancelled { filesLoading = false }
  }

  private func openPreview() {
    guard let path = previewName, let data = previewData else { return }
    let name = URL(fileURLWithPath: path).lastPathComponent
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("thoth-edge-\(name)")
    do {
      try data.write(to: target)
      NSWorkspace.shared.open(target)
    } catch {
      filesError = "Could not open \(name)."
    }
  }

  private func addPreviewToTask() {
    guard let path = previewName, let endpoint = selectedFilesEndpoint else { return }
    let name = URL(fileURLWithPath: path).lastPathComponent
    taskInputs.append(.init(name: name, path: path, endpoint: endpoint.name))
    OmiMotion.withGated(.easeInOut(duration: 0.2)) { sidePane = .tasks }
  }


  private func edgeTaskCard(_ task: EdgeTimelineClient.ThothTask) -> some View {
    let open = expandedEdgeTask == task.id
    let params = task.params ?? [:]
    let edits = paramEdits[task.id] ?? params
    let dirty = edits != params
    return VStack(alignment: .leading, spacing: OmiSpacing.xs) {
      HStack(spacing: OmiSpacing.xs) {
        taskStateBadge(task.status)
        Text(task.title).lineLimit(open ? 4 : 2)
        Spacer()
        if let progress = task.progress {
          Text("\(progress.done)/\(progress.total)").inkStyle(.prose, color: Ink.secondary)
        }
        Image(systemName: open ? "chevron.up" : "chevron.down")
          .scaledFont(size: OmiType.caption)
          .foregroundStyle(Ink.secondary)
      }
      .contentShape(Rectangle())
      .onTapGesture {
        expandedEdgeTask = open ? nil : task.id
        if !open, paramEdits[task.id] == nil { paramEdits[task.id] = params }
      }
      if open {
        if let request = task.request { Text(request).textSelection(.enabled) }
        if let steps = task.steps, !steps.isEmpty, task.planIssue == nil {
          ForEach(steps, id: \.id) { step in
            edgeStepRow(task, step)
          }
        }
        if let error = task.error, !error.isEmpty {
          Text(error).foregroundStyle(Ink.errorRed).scaledFont(size: OmiType.caption)
        }
        edgeTaskControls(task, dirty: dirty)
      }
    }
    .padding(OmiSpacing.sm)
    .background(Ink.rowFill, in: RoundedRectangle(cornerRadius: 10))
  }

  private func edgeStepRow(
    _ task: EdgeTimelineClient.ThothTask, _ step: EdgeTimelineClient.ThothStep
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: OmiSpacing.xs) {
        taskStateBadge(step.status)
        Text(step.kind).inkStyle(.prose, color: Ink.secondary)
        Text(step.title).lineLimit(2).scaledFont(size: OmiType.caption)
      }
      if let ask = step.ask, !ask.isEmpty, step.status == "waiting" {
        Text(ask)
          .scaledFont(size: OmiType.caption)
          .foregroundStyle(Ink.secondary)
          .textSelection(.enabled)
        if step.kind == "approve" {
          HStack(spacing: OmiSpacing.sm) {
            Button("Approve") {
              controlEdgeTask(task, action: "approve", step: step.id, approve: true)
            }
            .buttonStyle(OmiButtonStyle(.primary, size: .compact))
            Button("Reject") {
              controlEdgeTask(task, action: "approve", step: step.id, approve: false)
            }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          }
        } else {
          HStack(spacing: OmiSpacing.xs) {
            TextField("Answer the agent", text: answerBinding(step.id))
              .scaledFont(size: OmiType.caption)
            Button("Send") {
              controlEdgeTask(task, action: "answer", text: stepAnswers[step.id] ?? "", step: step.id)
              stepAnswers[step.id] = ""
            }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
            .disabled((stepAnswers[step.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func edgeTaskControls(_ task: EdgeTimelineClient.ThothTask, dirty: Bool) -> some View {
    if let issue = task.planIssue {
      Text(issue)
      Button("Review corrected plan") { controlEdgeTask(task, action: "replan") }
      Button("Cancel task") { controlEdgeTask(task, action: "stop") }
    } else if task.status == "pending_approval" {
      let params = task.params ?? [:]
      if !params.isEmpty {
        ForEach(params.keys.sorted(), id: \.self) { key in
          HStack(spacing: OmiSpacing.xs) {
            Text(key).scaledFont(size: OmiType.caption).foregroundStyle(Ink.secondary)
              .frame(width: 90, alignment: .leading)
            TextField(key, text: paramBinding(task.id, key))
              .scaledFont(size: OmiType.caption)
          }
        }
      }
      HStack(spacing: OmiSpacing.sm) {
        Button("Approve & run") { launchEdgeTask(task) }
          .buttonStyle(OmiButtonStyle(.primary, size: .compact))
        if dirty {
          Button("Save edits") { modifyEdgeTask(task) }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        }
        Button("Reject") { controlEdgeTask(task, action: "stop") }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
      }
    } else {
      HStack(spacing: OmiSpacing.sm) {
        switch task.status {
        case "running", "queued", "waiting":
          Button("Pause") { controlEdgeTask(task, action: "pause") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          Button("Stop") { controlEdgeTask(task, action: "stop") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        case "paused":
          Button("Resume") { controlEdgeTask(task, action: "resume") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          Button("Stop") { controlEdgeTask(task, action: "stop") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        case "failed":
          Button("Retry") { controlEdgeTask(task, action: "retry") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          Button("Stop") { controlEdgeTask(task, action: "stop") }
            .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        default:
          EmptyView()
        }
      }
    }
  }

  private func paramBinding(_ taskId: String, _ key: String) -> Binding<String> {
    Binding(
      get: { paramEdits[taskId]?[key] ?? "" },
      set: { value in
        var edits = paramEdits[taskId] ?? [:]
        edits[key] = value
        paramEdits[taskId] = edits
      })
  }

  private func answerBinding(_ stepId: String) -> Binding<String> {
    Binding(
      get: { stepAnswers[stepId] ?? "" },
      set: { stepAnswers[stepId] = $0 })
  }

  private func launchEdgeTask(_ task: EdgeTimelineClient.ThothTask) {
    let edits = paramEdits[task.id] ?? [:]
    var text = ""
    if edits != (task.params ?? [:]), !edits.isEmpty,
      let data = try? JSONEncoder().encode(edits),
      let encoded = String(data: data, encoding: .utf8)
    {
      text = encoded
    }
    controlEdgeTask(task, action: "launch", text: text)
  }

  private func modifyEdgeTask(_ task: EdgeTimelineClient.ThothTask) {
    guard let edits = paramEdits[task.id],
      let data = try? JSONEncoder().encode(edits),
      let text = String(data: data, encoding: .utf8)
    else { return }
    controlEdgeTask(task, action: "modify", text: text)
  }

  private func controlEdgeTask(
    _ task: EdgeTimelineClient.ThothTask, action: String, text: String = "",
    step: String? = nil, approve: Bool? = nil
  ) {
    guard let client else { return }
    let ownerToken = token
    Task {
      do {
        _ = try await client.controlThothTask(
          token: ownerToken, taskId: task.id, action: action, text: text,
          step: step, approve: approve)
        await reloadTasks(ownerToken)
      } catch {
        if token == ownerToken { tasksError = "Task control failed." }
      }
    }
  }

  private func taskStateBadge(_ state: String) -> some View {
    let (icon, color) = taskStateAppearance(state)
    return HStack(spacing: 4) {
      Image(systemName: icon)
      Text(state.replacingOccurrences(of: "_", with: " ").capitalized)
    }
    .scaledFont(size: OmiType.caption)
    .foregroundStyle(color)
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(color.opacity(0.12), in: Capsule())
    .accessibilityLabel("Task \(state)")
  }

  private func taskStateAppearance(_ state: String) -> (String, Color) {
    switch state {
    case "done": return ("checkmark.circle.fill", Ink.listeningGreen)
    case "running", "queued": return ("arrow.triangle.2.circlepath", Ink.accent)
    case "waiting": return ("questionmark.circle.fill", Color.orange)
    case "pending_approval": return ("hand.raised.fill", Color.orange)
    case "paused": return ("pause.circle.fill", Ink.secondary)
    case "cancelled": return ("xmark.circle", Ink.secondary)
    case "failed": return ("exclamationmark.circle.fill", Ink.errorRed)
    default: return ("clock", Ink.secondary)
    }
  }

  private func taskStateColor(_ state: String) -> Color {
    taskStateAppearance(state).1
  }

  /// Semantic lane colors — the observation kind is categorical data, so each
  /// gets a fixed system-semantic hue (like Screen Time categories).
  private func laneColor(_ lane: String) -> Color {
    switch lane.components(separatedBy: " · ").first ?? lane {
    case "Voice": return Color(hex: 0x91C6FB)
    case "Digital": return Color(hex: 0xB9A4FF)
    case "Physical", "Occupancy": return Color(hex: 0x86DFC0)
    case "Activity": return Color(hex: 0x5EEAD4)
    case "Location": return Color(hex: 0x8DD5DE)
    case "Calendar": return Color(hex: 0xEDC295)
    case "Tasks": return Color(hex: 0xE4A8CC)
    case "Pins": return Color(hex: 0xFFD776)
    default: return Color(hex: 0xA3AABD)
    }
  }

  private static func relativeAge(_ date: Date) -> String {
    let age = Date().timeIntervalSince(date)
    if age < 60 { return "just now" }
    if age < 3600 { return "\(Int(age / 60)) min ago" }
    if age < 86400 { return "\(Int(age / 3600)) hr ago" }
    return date.formatted(date: .abbreviated, time: .shortened)
  }

  private func loadTaskFile(_ task: EdgeTimelineClient.LocalTask, name: String) {
    let ownerToken = token
    Task {
      for endpoint in fileEndpoints {
        if let text = try? await client?.readTaskFile(
          endpoint: endpoint, path: "tasks/\(task.taskId)/\(name)") {
          if !Task.isCancelled, token == ownerToken {
            selectedTaskID = task.id
            taskResult = text
          }
          return
        }
      }
    }
  }

  private func reloadTasks(_ ownerToken: String) async {
    guard let client else { return }
    do {
      let list = try await client.tasks(token: ownerToken)
      let graph = (try? await client.thothTasks(token: ownerToken)) ?? edgeTasks
      let eps = fileEndpoints.isEmpty
        ? (try? await client.fileEndpoints(token: ownerToken)) ?? [] : fileEndpoints
      if !Task.isCancelled, token == ownerToken {
        tasks = list.sorted { $0.createdAt > $1.createdAt }
        edgeTasks = graph
          .filter { $0.template != "local.task" }
          .sorted { a, b in
            let pending = { (t: EdgeTimelineClient.ThothTask) in
              t.status == "pending_approval" || t.status == "waiting" ? 0 : 1
            }
            if pending(a) != pending(b) { return pending(a) < pending(b) }
            return (a.updated ?? 0) > (b.updated ?? 0)
          }
        fileEndpoints = eps
        tasksError = nil
      }
    } catch {
      if !Task.isCancelled, token == ownerToken { tasksError = "Unable to load tasks." }
    }
  }

  private func runTask() {
    let prompt = taskPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let client, !runningTask, !prompt.isEmpty else { return }
    let ownerToken = token
    var inputs = taskInputs
    let fileName = taskInputName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !fileName.isEmpty {
      inputs.append(.init(name: fileName, endpoint: taskInputEndpoint.isEmpty ? nil : taskInputEndpoint))
    }
    runningTask = true
    tasksError = nil
    Task {
      defer { if token == ownerToken { runningTask = false } }
      do {
        if inputs.isEmpty {
          let result = try await client.thothChat(token: ownerToken, text: prompt)
          if token == ownerToken {
            chatReply = result.mode == "reply" ? (result.reply ?? "") : nil
          }
        } else {
          _ = try await client.runTask(token: ownerToken, prompt: prompt, inputs: inputs)
        }
        if token == ownerToken { taskPrompt = ""; taskInputs = [] }
        try? await Task.sleep(for: .seconds(1))
        await reloadTasks(ownerToken)
      } catch {
        if token == ownerToken { tasksError = "Edge Brain could not start the task." }
      }
    }
  }

  private func loadTaskResult(_ task: EdgeTimelineClient.LocalTask) {
    let ownerToken = token
    Task {
      // Task artifacts live in the endpoint that serves the brain's workspace.
      for endpoint in fileEndpoints {
        for file in task.files where file == "result.md" || file.hasSuffix(".md") {
          if let text = try? await client?.readTaskFile(
            endpoint: endpoint, path: "tasks/\(task.taskId)/\(file)") {
            if !Task.isCancelled, token == ownerToken {
              selectedTaskID = task.id
              taskResult = text
            }
            return
          }
        }
      }
      if !Task.isCancelled, token == ownerToken {
        selectedTaskID = task.id
        taskResult = "Result files exist on the Edge Brain (\(task.files.joined(separator: ", "))) but could not be fetched."
      }
    }
  }

  private func connect() {
    guard let client, !connecting, !accessKey.isEmpty else { return }
    connecting = true
    failure = nil
    Task {
      defer { connecting = false }
      do {
        token = try await client.signIn(secret: accessKey)
        accessKey = ""
        EdgeFleetBridge.currentClient = client
        EdgeFleetBridge.currentToken = token
        fleet.start()
      } catch {
        failure = "Unable to connect. Check the Edge Brain address and access key."
      }
    }
  }

  /// Edge mode renders this view instead of `DesktopHomeView`, which is the
  /// only other snapshot publisher — without this the automation bridge would
  /// report the initial `launching`/`isRestoringAuth` values forever.
  private func publishEdgeSnapshot() {
    guard DesktopAutomationLaunchOptions.isEnabled else { return }
    DesktopAutomationStateStore.shared.update(
      DesktopAutomationSnapshot(
        bridgeEnabled: true,
        bridgePort: DesktopAutomationLaunchOptions.port,
        bundleIdentifier: Bundle.main.bundleIdentifier ?? "unknown",
        appState: token.isEmpty ? "sign-in" : "ready",
        selectedTab: sidePane == .tasks ? "tasks" : (sidePane == .chat ? "chat" : (sidePane == .files ? "files" : "timeline")),
        selectedTabIndex: nil,
        selectedSettingsSection: nil,
        highlightedSettingId: nil,
        homeMode: nil,
        shellVariant: DesktopAutomationSnapshot.singleShellVariant,
        chatFirstRoute: "edge",
        visibleChatFirstRoute: "edge",
        pendingFocusKind: nil,
        acknowledgedFocusKind: nil,
        focusedEntityID: nil,
        isFocusedEntityAcknowledged: false,
        showsPrimarySidebar: false,
        isSidebarCollapsed: false,
        hasCompletedOnboarding: true,
        isSignedIn: !token.isEmpty,
        accountUserID: nil,
        accountEmail: nil,
        isRestoringAuth: false,
        isAppActive: NSApp.isActive,
        mainWindowTitle: "Edge Brain",
        floatingBarVisible: false,
        askOmiOpen: false,
        askOmiFocused: false,
        floatingBarFrame: nil,
        floatingBarVoiceListening: false,
        floatingBarVoiceDictating: false,
        floatingBarVoiceResponseActive: false,
        floatingBarUsesNotchIsland: false,
        updatedAt: ISO8601DateFormatter().string(from: Date())
      ))
  }

  private func disconnect() {
    token = ""
    snapshot = nil
    selected = nil
    rangeStart = nil
    sidePane = nil
    attachSelection = false
    linkedTask = nil
    chatMessages = []
    draft = ""
    failure = nil
    chatError = nil
    sending = false
    tasks = []
    tasksError = nil
    selectedTaskID = nil
    taskResult = nil
    taskInputs = []
    filesEndpointName = ""
    filesPath = "/"
    filesEntries = []
    filesError = nil
    previewName = nil
    previewData = nil
    reportConfig = nil
    EdgeFleetBridge.currentClient = nil
    EdgeFleetBridge.currentToken = nil
    fleet.stop()
  }

  private func refreshTimeline(_ query: TimelineQuery) async {
    guard let client else { return }
    do {
      let latest = try await client.timeline(token: query.token, minutes: query.minutes, end: query.end)
      guard !Task.isCancelled, self.query == query else { return }
      snapshot = latest
      failure = nil
      fleet.noteTimelineDevices(latest.minutes.flatMap { minute in
        minute.observations.map { ($0.device, minute.minute) }
      })
      if selectedMinute == nil {
        selected = latest.minutes.first(where: { !$0.observations.isEmpty })?.minute ?? latest.minutes.first?.minute
        rangeStart = nil
        attachSelection = false
      }
    } catch EdgeTimelineClient.Failure.credentials {
      guard !Task.isCancelled, token == query.token else { return }
      disconnect()
      failure = "Your Edge Brain session expired. Connect again."
    } catch {
      if !Task.isCancelled, self.query == query {
        failure = snapshot == nil ? "Edge Brain unavailable" : "Edge Brain unavailable · showing the last update"
      }
    }
  }

  private func reloadMessages(_ ownerToken: String) async {
    guard let client else { return }
    do {
      let messages = try await client.messages(token: ownerToken)
      if !Task.isCancelled, token == ownerToken {
        chatMessages = messages
        chatError = nil
      }
    } catch {
      if !Task.isCancelled, token == ownerToken { chatError = "Unable to load Edge Brain chat." }
    }
  }

  private func send() {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let client, !sending, !text.isEmpty else { return }
    let ownerToken = token
    let interval = attachSelection ? selection : nil
    sending = true
    chatError = nil
    Task {
      defer { if token == ownerToken { sending = false } }
      do {
        let prompt = interval.map { "For the timeline interval " + OmiDateFormat.range($0.start, $0.end) + " — " + text } ?? text
        _ = try await client.thothChat(token: ownerToken, text: prompt)
        guard token == ownerToken else { return }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
        await reloadMessages(ownerToken)
      } catch {
        if token == ownerToken { chatError = "Edge Brain could not send this message." }
      }
    }
  }
}

extension EdgeTimelineClient.Timeline.Minute.Observation {
  fileprivate var displayID: [String] { [device, id] }
}

private struct ThothConnections: View {
  let client: EdgeTimelineClient
  let token: String
  @Environment(\.dismiss) private var dismiss
  @State private var providers: [EdgeTimelineClient.Connection] = []
  @State private var selected: String?
  @State private var loading = false
  @State private var error: String?
  @State private var device: EdgeTimelineClient.ConnectionResponse?
  @State private var files: [EdgeTimelineClient.ResourceLink]?
  @State private var operation: Task<Void, Never>?
  @State private var removal: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Integrations").font(.title2.bold())
        Spacer()
        Button("Refresh") { run { try await reload() } }.disabled(loading)
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      if loading { ProgressView().controlSize(.small) }
      if let error { Text(error).foregroundStyle(.secondary) }
      HStack(alignment: .top, spacing: 16) {
        List(providers, selection: $selected) { provider in
          VStack(alignment: .leading) {
            Text(provider.title).font(.headline)
            Text(!provider.active.isEmpty ? provider.active :
              !provider.configured ? "Setup required" : provider.local ? "Select folder" : "Not connected")
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }.padding(.vertical, 6).tag(provider.id)
        }.frame(width: 185).disabled(loading)
        if let p = providers.first(where: { $0.id == selected }) {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              Text(p.title).font(.headline)
              Text(p.description).fixedSize(horizontal: false, vertical: true)
              if p.local && p.accounts.isEmpty { Text("No matching folders found.") }
              ForEach(p.accounts, id: \.self) { account in
                HStack {
                  Button { run { try await choose(p.id, account, "select") } } label: {
                    Label(account, systemImage: account == p.active ? "checkmark.circle.fill" : "circle")
                  }.buttonStyle(.plain)
                  Spacer()
                  if !p.local || p.active == account { Button("Disconnect") { removal = account } }
                }
              }
              if !p.local {
                if p.configured { Button("Add account") { run { try await connect(p.id) } } }
                else { Text("Configure the OAuth client on your Brain to connect an account.").foregroundStyle(.secondary) }
              }
              if !p.active.isEmpty {
                Text("Browse in Thothcraft").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128))], alignment: .leading) {
                  ForEach(p.collections ?? [.init(id: "files", name: "Browse files")]) { option in
                    Button(option.name) {
                      files = nil
                      run { files = try await client.connection(token, p.id, ["action":"resources", "account":p.active, "collection":option.id]).items }
                    }
                  }
                }
              }
              if let files { if files.isEmpty { Text("No items found.") }; links(files) }
              Divider()
              Text("Open in browser").font(.headline)
              links(p.services)
            }.frame(maxWidth: .infinity, alignment: .leading).disabled(loading)
            if let device, let code = device.code, let url = device.url, url.scheme == "https" {
              Text(code).font(.title3).textSelection(.enabled)
              Link("Enter code in browser", destination: url)
            }
          }.alert(p.local ? "Disconnect this folder?" : "Disconnect this account?", isPresented: Binding(get: { removal != nil },set: { if !$0 { removal = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) {
              if let account = removal { run { try await choose(p.id, account, "remove") } }
            }
          }
        }
      }
    }.padding(24).frame(width: 650, height: 500)
      .onChange(of: selected) { _, _ in files = nil; error = nil }
      .onAppear { run { try await reload() } }
      .onDisappear { operation?.cancel() }
  }
  private func links(_ rows: [EdgeTimelineClient.ResourceLink]) -> some View {
    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
      if row.url.scheme == "https" || (selected == "obsidian" && row.url.scheme == "obsidian" && row.url.host == "open") {
        Link(row.name, destination: row.url)
      }
    }
  }
  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !loading else { return }
    error = nil
    loading = true
    operation = Task { @MainActor in
      defer { loading = false; device = nil }
      do { try await action() } catch { self.error = "Connection unavailable. Check access and try again." }
    }
  }
  private func reload() async throws {
    providers = try await client.connections(token)
    if selected == nil { selected = providers.first?.id }
    files = nil
  }
  private func choose(_ id: String, _ value: String, _ action: String) async throws {
    _ = try await client.connection(token, id, ["action":action, "account":value])
    try await reload()
  }
  private func connect(_ id: String) async throws {
    if id == "google" {
      let listener = try await LoopbackCallbackListener.start()
      let auth = try await client.googleConsent(token, port: listener.port)
      guard let url = auth.authUrl, url.scheme == "https", url.host == "accounts.google.com",
        NSWorkspace.shared.open(url) else { throw URLError(.badURL) }
      let callback = try await listener.waitForCode(timeoutSeconds: 300)
      guard callback.state == auth.state else { throw URLError(.badServerResponse) }
      try Task.checkCancellation()
      _ = try await client.connection(token,"google/code",["state":callback.state,"code":callback.code])
    } else {
      let auth = try await client.connection(token,id,["action":"start"])
      guard let state = auth.state else { throw URLError(.badServerResponse) }
      device = auth
      var interval = auth.interval ?? 5
      while !Task.isCancelled {
        try await Task.sleep(for: .seconds(max(5, interval)))
        let status = try await client.connection(token,id,["action":"poll","state":state])
        if status.connected == true { break }
        interval = status.interval ?? interval
      }
    }
    try await reload()
  }
}
