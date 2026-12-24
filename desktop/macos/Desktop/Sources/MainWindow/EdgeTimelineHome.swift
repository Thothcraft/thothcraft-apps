import Foundation
import OmiTheme
import SwiftUI

enum EdgeDesktopProfile {
  static var endpoint: String? {
    guard AppBuild.isNamedDevelopmentBundle else {
      log("EdgeDesktopProfile: not a named development bundle — edge disabled")
      return nil
    }
    BundleEnvironment.loadIfNeeded()
    guard let raw = getenv("THOTH_EDGE_URL") else {
      log("EdgeDesktopProfile: THOTH_EDGE_URL not set — edge disabled")
      return nil
    }
    let value = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    log("EdgeDesktopProfile: edge endpoint \(value)")
    return value
  }

  /// Optional pre-provisioned local access key — skips manual sign-in on
  /// LAN/edge clients where typing the key isn't practical (headless boxes).
  static var accessKey: String? {
    guard let raw = getenv("THOTH_EDGE_ACCESS_KEY") else { return nil }
    let key = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty ? nil : key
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

  let client: EdgeTimelineClient?
  @State private var accessKey = ""
  @State private var token = ""
  @State private var connecting = false
  @State private var failure: String?
  @State private var snapshot: EdgeTimelineClient.Timeline?
  @State private var selected: Date?
  @State private var rangeStart: Date?
  @State private var minutes = 60
  @State private var end: Date?
  @State private var chatOpen = false
  @State private var attachSelection = false
  @State private var chatMessages: [EdgeTimelineClient.ChatMessage] = []
  @State private var draft = ""
  @State private var sending = false
  @State private var chatError: String?

  @State private var tasksOpen = true
  @State private var tasks: [EdgeTimelineClient.LocalTask] = []
  @State private var taskPrompt = ""
  @State private var taskFileName = ""
  @State private var taskInputs: [String] = []
  @State private var runningTaskId = ""
  @State private var taskActivity = ""
  @State private var taskError: String?
  @State private var openTaskId = ""
  @State private var openTaskResult = ""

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
          .onAppear {
            if let key = EdgeDesktopProfile.accessKey, accessKey.isEmpty, token.isEmpty {
              accessKey = key
              connect()
            }
          }
      } else {
        HSplitView {
          timelinePane
            .frame(minWidth: 440, maxWidth: .infinity)
          if tasksOpen {
            tasksPane
              .frame(minWidth: 320, idealWidth: 400)
              .transition(.move(edge: .trailing))
          }
          if chatOpen {
            chatPane
              .frame(minWidth: 295, idealWidth: 370)
              .transition(.move(edge: .trailing))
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
    .task(id: chatOpen && !token.isEmpty) {
      if chatOpen, !token.isEmpty { await reloadMessages(token) }
    }
    .task(id: tasksOpen && !token.isEmpty) {
      guard tasksOpen, !token.isEmpty else { return }
      let ownerToken = token
      repeat {
        await reloadTasks(ownerToken)
        try? await Task.sleep(for: .seconds(4))
      } while !Task.isCancelled
    }
    .onEscapeKey(priority: .content) {
      guard chatOpen else { return false }
      chatOpen = false
      return true
    }
  }

  private var signIn: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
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
          Button(tasksOpen ? "Hide Tasks" : "Agent Tasks") {
            OmiMotion.withGated(.easeInOut(duration: 0.2)) { tasksOpen.toggle() }
          }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          Button(chatOpen ? "Hide Chat" : "Open Chat") {
            OmiMotion.withGated(.easeInOut(duration: 0.2)) { chatOpen.toggle() }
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
              Text(lane)
                .lineLimit(1).frame(width: laneWidth, alignment: .leading)
              ForEach(timeline) { minute in
                let hits = minute.observations.filter {
                  EdgeTimelineLanes.row(kind: $0.kind, device: $0.device) == lane
                }
                let empty = hits.contains { EdgeTimelineLanes.occupied(kind: $0.kind, label: $0.label) == false }
                  && !hits.contains { EdgeTimelineLanes.occupied(kind: $0.kind, label: $0.label) == true }
                Capsule()
                  .fill(hits.isEmpty ? Ink.wash : empty ? Ink.primary.opacity(0.3) : Ink.primary)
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
          OmiMotion.withGated(.easeInOut(duration: 0.2)) { chatOpen = true }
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
          if let stats = EdgeTimelineLanes.stats(item.detail) {
            DisclosureGroup("Details · \(stats.count) values") {
              Grid(alignment: .leading, horizontalSpacing: OmiSpacing.md, verticalSpacing: 2) {
                ForEach(stats.indices, id: \.self) { index in
                  GridRow {
                    Text(stats[index].key).inkStyle(.prose, color: Ink.secondary)
                    Text(stats[index].value).monospacedDigit().textSelection(.enabled)
                  }
                }
              }
            }
          } else if let detail = item.detail, !detail.isEmpty {
            DisclosureGroup("Details") { Text(detail).textSelection(.enabled) }
          }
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

  private var tasksPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Agent Tasks").inkStyle(.firstTitle)
        Spacer()
        DismissButton { tasksOpen = false }
      }

      VStack(alignment: .leading, spacing: OmiSpacing.sm) {
        TextField("Describe the task for the edge agent", text: $taskPrompt, axis: .vertical)
          .lineLimit(2...4)
          .disabled(!runningTaskId.isEmpty)
        HStack {
          TextField("File on brain (name only, optional)", text: $taskFileName)
          Button("Add") {
            let name = taskFileName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            taskInputs.append(name)
            taskFileName = ""
          }
          .buttonStyle(OmiButtonStyle(.secondary, size: .compact))
          .disabled(taskFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !runningTaskId.isEmpty)
        }
        ForEach(taskInputs, id: \.self) { name in
          HStack {
            Text(name).inkStyle(.prose, color: Ink.secondary)
            Spacer()
            Button {
              taskInputs.removeAll { $0 == name }
            } label: {
              Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .disabled(!runningTaskId.isEmpty)
          }
        }
        HStack {
          Button(runningTaskId.isEmpty ? "Run on edge brain" : "Running…", action: runTask)
            .buttonStyle(OmiButtonStyle(.primary, size: .compact))
            .disabled(
              !runningTaskId.isEmpty
                || taskPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
          if !runningTaskId.isEmpty, !taskActivity.isEmpty {
            Text(taskActivity)
              .inkStyle(.prose, color: Ink.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        if let taskError { Text(taskError).foregroundStyle(Ink.errorRed) }
      }

      ScrollView {
        LazyVStack(alignment: .leading, spacing: OmiSpacing.sm) {
          ForEach(tasks) { task in
            taskCard(task)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(OmiSpacing.lg)
    .accessibilityIdentifier("edge-tasks-pane")
  }

  private func taskCard(_ task: EdgeTimelineClient.LocalTask) -> some View {
    VStack(alignment: .leading, spacing: OmiSpacing.xs) {
      HStack(alignment: .top) {
        Text(task.prompt).lineLimit(3).textSelection(.enabled)
        Spacer()
        Text(task.state)
          .inkStyle(.prose, color: task.state == "done" ? Ink.primary : task.state == "failed" ? Ink.errorRed : Ink.secondary)
      }
      Text("\(task.id) · \(task.files.count) files" + (task.model.map { " · \($0)" } ?? ""))
        .inkStyle(.prose, color: Ink.secondary)
      if openTaskId == task.id {
        if !openTaskResult.isEmpty {
          Text(openTaskResult).textSelection(.enabled)
        }
        if !task.files.isEmpty {
          Text(task.files.joined(separator: "\n"))
            .inkStyle(.prose, color: Ink.secondary)
            .textSelection(.enabled)
        }
      }
    }
    .padding(OmiSpacing.sm)
    .background(Ink.wash, in: RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
    .onTapGesture { toggleTaskDetail(task) }
  }

  private func toggleTaskDetail(_ task: EdgeTimelineClient.LocalTask) {
    if openTaskId == task.id {
      openTaskId = ""
      openTaskResult = ""
      return
    }
    openTaskId = task.id
    openTaskResult = ""
    guard task.files.contains("result.md"), let client else { return }
    let ownerToken = token
    Task {
      if let text = try? await client.taskFile(token: ownerToken, taskId: task.id, path: "result.md"),
        !Task.isCancelled, openTaskId == task.id {
        openTaskResult = text
      }
    }
  }

  private func reloadTasks(_ ownerToken: String) async {
    guard let client else { return }
    do {
      let latest = try await client.listTasks(token: ownerToken)
      if !Task.isCancelled, token == ownerToken {
        tasks = latest.sorted { $0.createdAt > $1.createdAt }
      }
    } catch {
      if !Task.isCancelled, token == ownerToken, tasks.isEmpty {
        taskError = "Unable to load edge tasks."
      }
    }
  }

  private func runTask() {
    let prompt = taskPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let client, runningTaskId.isEmpty, !prompt.isEmpty else { return }
    let ownerToken = token
    let inputNames = taskInputs
    taskError = nil
    taskActivity = "starting…"
    Task {
      do {
        let id = try await client.runTask(token: ownerToken, prompt: prompt, inputNames: inputNames)
        guard !Task.isCancelled, token == ownerToken else { return }
        runningTaskId = id
        taskPrompt = ""
        taskInputs = []
        await reloadTasks(ownerToken)
        while !Task.isCancelled, token == ownerToken, runningTaskId == id {
          do {
            let status = try await client.taskStatus(token: ownerToken, taskId: id)
            taskActivity = status.activity
            if status.state == "done" || status.state == "failed" {
              runningTaskId = ""
              taskActivity = ""
              await reloadTasks(ownerToken)
              break
            }
          } catch {
            break
          }
          try? await Task.sleep(for: .seconds(3))
        }
      } catch {
        if token == ownerToken {
          taskError = "Edge Brain could not start the task."
          taskActivity = ""
        }
      }
    }
  }

  private var chatPane: some View {
    VStack(alignment: .leading, spacing: OmiSpacing.md) {
      HStack {
        Text("Chat").inkStyle(.firstTitle)
        Spacer()
        DismissButton { chatOpen = false }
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

  private func connect() {
    guard let client, !connecting, !accessKey.isEmpty else { return }
    connecting = true
    failure = nil
    Task {
      defer { connecting = false }
      do {
        token = try await client.signIn(secret: accessKey)
        accessKey = ""
        log("EdgeTimelineHome: signed in")
      } catch {
        log("EdgeTimelineHome: sign-in failed — \(error)")
        failure = "Unable to connect. Check the Edge Brain address and access key."
      }
    }
  }

  private func disconnect() {
    token = ""
    snapshot = nil
    selected = nil
    rangeStart = nil
    chatOpen = false
    attachSelection = false
    chatMessages = []
    draft = ""
    failure = nil
    chatError = nil
    sending = false
    tasksOpen = false
    tasks = []
    taskPrompt = ""
    taskFileName = ""
    taskInputs = []
    runningTaskId = ""
    taskActivity = ""
    taskError = nil
    openTaskId = ""
    openTaskResult = ""
  }

  private func refreshTimeline(_ query: TimelineQuery) async {
    guard let client else { return }
    do {
      let latest = try await client.timeline(token: query.token, minutes: query.minutes, end: query.end)
      guard !Task.isCancelled, self.query == query else { return }
      snapshot = latest
      failure = nil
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
