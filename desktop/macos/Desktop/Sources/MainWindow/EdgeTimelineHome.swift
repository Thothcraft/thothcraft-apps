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

  enum SidePane { case chat, tasks }

  let client: EdgeTimelineClient?
  @StateObject private var fleet = EdgeFleetBridge()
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
  @State private var runningTask = false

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
          fleetBar
          HSplitView {
            timelinePane
              .frame(minWidth: 440, maxWidth: .infinity)
            if let sidePane {
              Group {
                switch sidePane {
                case .chat: chatPane
                case .tasks: tasksPane
                }
              }
              .frame(minWidth: 295, idealWidth: 370)
              .transition(.move(edge: .trailing))
            }
          }
        }
      }
    }
    .padding(.top, OmiSpacing.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Ink.surface)
    .task(id: query) {
      let current = query
      guard !current.token.isEmpty else { return }
      repeat {
        await refreshTimeline(current)
        guard current.end == nil else { return }
        try? await Task.sleep(for: .seconds(5))
      } while !Task.isCancelled
    }
    .task(id: sidePane == .chat && !token.isEmpty) {
      if sidePane == .chat, !token.isEmpty { await reloadMessages(token) }
    }
    .task(id: sidePane == .tasks && !token.isEmpty) {
      guard sidePane == .tasks, !token.isEmpty else { return }
      let owner = token
      repeat {
        await reloadTasks(owner)
        try? await Task.sleep(for: .seconds(5))
      } while !Task.isCancelled && sidePane == .tasks && token == owner
    }
    .onEscapeKey(priority: .content) {
      guard sidePane != nil else { return false }
      sidePane = nil
      return true
    }
    .task {
      // Seeded deployments (THOTH_EDGE_ACCESS_KEY in the bundle env) sign in
      // without showing the access-key screen.
      guard token.isEmpty, accessKey.isEmpty,
        let seeded = getenv("THOTH_EDGE_ACCESS_KEY")
      else { return }
      accessKey = String(cString: seeded).trimmingCharacters(in: .whitespacesAndNewlines)
      connect()
    }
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
        HStack {
          VStack(alignment: .leading, spacing: OmiSpacing.xs) {
            Text("Timeline").inkStyle(.firstTitle)
            Text(failure ?? (snapshot == nil ? "Connecting to Edge Brain…" : "Edge Brain connected"))
              .inkStyle(.prose, color: Ink.secondary)
          }
          Spacer()
          Button("Disconnect", action: disconnect).buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          Button(sidePane == .tasks ? "Hide Tasks" : "Tasks") {
            OmiMotion.withGated(.easeInOut(duration: 0.2)) {
              sidePane = sidePane == .tasks ? nil : .tasks
            }
          }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          Button(sidePane == .chat ? "Hide Chat" : "Open Chat") {
            OmiMotion.withGated(.easeInOut(duration: 0.2)) {
              sidePane = sidePane == .chat ? nil : .chat
            }
          }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
        }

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
      .padding(OmiSpacing.lg)
    }
    .accessibilityIdentifier("edge-timeline-home")
  }

  private func minuteGrid(_ snapshot: EdgeTimelineClient.Timeline) -> some View {
    let timeline = Array(snapshot.minutes.reversed())
    let lanes = Set(timeline.flatMap { $0.observations.map(\.kind) }).sorted()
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
                Text(OmiDateFormat.time(minute.minute))
                  .lineLimit(1).minimumScaleFactor(0.75)
                  .frame(width: cellWidth, height: 28)
                  .background(minute.minute == selected ? Ink.wash : Color.clear, in: Capsule())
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
              Text(lane.capitalized)
                .lineLimit(1).frame(width: laneWidth, alignment: .leading)
              ForEach(timeline) { minute in
                Capsule()
                  .fill(minute.observations.contains(where: { $0.kind == lane }) ? Ink.primary : Ink.wash)
                  .frame(width: cellWidth, height: 5)
                  .accessibilityHidden(true)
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
      Text("Context Report").inkStyle(.firstTitle)
      if let report = visibleReport {
        Text("\(OmiDateFormat.timestamp(report.start)) · \(report.status.capitalized)")
          .inkStyle(.prose, color: Ink.secondary)
        if let summary = report.summary { Text(summary).textSelection(.enabled) }
      } else {
        Text("No reports in this window").inkStyle(.prose, color: Ink.secondary)
      }
    }
  }

  private var chatPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Chat").inkStyle(.firstTitle)
        Spacer()
        DismissButton { sidePane = nil }
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: OmiSpacing.md) {
          ForEach(chatMessages) { message in
            VStack(alignment: .leading, spacing: OmiSpacing.xs) {
              Text(message.sender == "human" ? "You" : "Edge Brain")
                .inkStyle(.prose, color: Ink.secondary)
              Text(message.text).textSelection(.enabled)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let selection {
        Toggle(
          "Use \(OmiDateFormat.range(selection.start, selection.end))",
          isOn: $attachSelection
        )
        .toggleStyle(OmiToggleStyle())
      }
      if let chatError { Text(chatError).foregroundStyle(Ink.errorRed) }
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

  private var tasksPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Tasks").inkStyle(.firstTitle)
        Spacer()
        DismissButton { sidePane = nil }
      }
      VStack(alignment: .leading, spacing: OmiSpacing.sm) {
        TextField("Ask the Edge agent to do something", text: $taskPrompt)
          .onSubmit(runTask)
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
        }
        Button(runningTask ? "Starting…" : "Run Task", action: runTask)
          .buttonStyle(OmiButtonStyle(.primary, size: .compact))
          .disabled(
            runningTask || taskPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if let tasksError { Text(tasksError).foregroundStyle(Ink.errorRed) }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: OmiSpacing.sm) {
          ForEach(tasks) { task in
            VStack(alignment: .leading, spacing: OmiSpacing.xs) {
              HStack {
                Circle()
                  .fill(taskStateColor(task.state))
                  .frame(width: 7, height: 7)
                Text(task.state.capitalized).inkStyle(.prose, color: Ink.secondary)
                Spacer()
                if let model = task.model, !model.isEmpty {
                  Text(model).inkStyle(.prose, color: Ink.secondary)
                }
              }
              Text(task.prompt).lineLimit(3).textSelection(.enabled)
              if selectedTaskID == task.id, let taskResult {
                Divider()
                Text(taskResult).textSelection(.enabled)
              } else if !task.files.isEmpty {
                Button("Show result") { loadTaskResult(task) }
                  .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
              }
            }
            .padding(OmiSpacing.sm)
            .background(Ink.rowFill, in: RoundedRectangle(cornerRadius: 8))
          }
        }
      }
    }
    .padding(OmiSpacing.lg)
    .accessibilityIdentifier("edge-timeline-tasks")
  }

  private func taskStateColor(_ state: String) -> Color {
    switch state {
    case "done": return Ink.listeningGreen
    case "running": return Ink.accent
    case "failed": return Ink.errorRed
    default: return Ink.secondary
    }
  }

  private func reloadTasks(_ ownerToken: String) async {
    guard let client else { return }
    do {
      let list = try await client.tasks(token: ownerToken)
      let eps = fileEndpoints.isEmpty
        ? (try? await client.fileEndpoints(token: ownerToken)) ?? [] : fileEndpoints
      if !Task.isCancelled, token == ownerToken {
        tasks = list.sorted { $0.createdAt > $1.createdAt }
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
    var inputs: [EdgeTimelineClient.LocalTask.Input] = []
    let fileName = taskInputName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !fileName.isEmpty {
      inputs.append(.init(name: fileName, endpoint: taskInputEndpoint.isEmpty ? nil : taskInputEndpoint))
    }
    runningTask = true
    tasksError = nil
    Task {
      defer { if token == ownerToken { runningTask = false } }
      do {
        _ = try await client.runTask(token: ownerToken, prompt: prompt, inputs: inputs)
        if token == ownerToken { taskPrompt = "" }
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

  private func disconnect() {
    token = ""
    snapshot = nil
    selected = nil
    rangeStart = nil
    sidePane = nil
    attachSelection = false
    chatMessages = []
    draft = ""
    failure = nil
    chatError = nil
    sending = false
    tasks = []
    tasksError = nil
    selectedTaskID = nil
    taskResult = nil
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
        try await client.send(token: ownerToken, text: text, interval: interval)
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
