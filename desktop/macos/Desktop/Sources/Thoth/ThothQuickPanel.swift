import AppKit

/// Edge status-item quick panel, two summons:
///   hover  → compact task field that talks to the edge brain's
///            conversational router (fast reply, or an approval-gated
///            task graph executed by the agent);
///   click  → small live view of the edge desktop (PNG stream from the
///            thoth-vnc control API); clicking the view opens the full
///            noVNC control window via ThothVncWindowController.
@MainActor
final class ThothQuickPanelController: NSObject, NSPopoverDelegate {
  static let shared = ThothQuickPanelController()

  private var inputPopover: NSPopover?
  private var previewPopover: NSPopover?
  private var field: NSTextField?
  private var statusLabel: NSTextField?
  private var headline: NSTextField?
  private var imageView: ClickableImageView?
  private var pollTimer: Timer?
  private var client: EdgeTimelineClient?
  private var token: String?

  /// The panel is useful when either half is configured.
  var isAvailable: Bool {
    ThothVncConfig.frameURL != nil || EdgeDesktopProfile.endpoint != nil
  }

  /// Hover summon: task input only.
  func showInput(relativeTo button: NSStatusBarButton, activity: String) {
    previewPopover?.performClose(nil)
    if inputPopover == nil { inputPopover = makeInputPopover() }
    guard let popover = inputPopover, !popover.isShown else { return }
    headline?.stringValue = "\(OmiDateFormat.time(Date()))   Thoth · \(activity)"
    // Hover on the status item is a real user summon.
    DesktopAutomationWindowPresentation.revealForUser()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeFirstResponder(field)
  }

  /// Click summon: live desktop view.
  func showPreview(relativeTo button: NSStatusBarButton) {
    inputPopover?.performClose(nil)
    if previewPopover == nil { previewPopover = makePreviewPopover() }
    guard let popover = previewPopover, !popover.isShown else { return }
    DesktopAutomationWindowPresentation.revealForUser()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    startPolling()
  }

  // MARK: - input popover

  private func makeInputPopover() -> NSPopover {
    let controller = NSViewController()
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 84))

    let head = NSTextField(labelWithString: "")
    head.frame = NSRect(x: 12, y: 60, width: 476, height: 16)
    head.font = .systemFont(ofSize: 11, weight: .medium)
    head.lineBreakMode = .byTruncatingTail
    self.headline = head
    view.addSubview(head)

    let field = NSTextField(frame: NSRect(x: 12, y: 30, width: 476, height: 24))
    field.placeholderString = "Ask anything…"
    field.font = .systemFont(ofSize: 12)
    field.bezelStyle = .roundedBezel
    field.target = self
    field.action = #selector(submitTask)
    self.field = field

    let status = NSTextField(labelWithString: "")
    status.frame = NSRect(x: 12, y: 8, width: 476, height: 16)
    status.font = .systemFont(ofSize: 10)
    status.textColor = .secondaryLabelColor
    self.statusLabel = status

    view.addSubview(field); view.addSubview(status)
    controller.view = view
    return makePopover(controller)
  }

  // MARK: - preview popover

  private func makePreviewPopover() -> NSPopover {
    let controller = NSViewController()
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 272))

    let image = ClickableImageView(frame: NSRect(x: 10, y: 30, width: 480, height: 232))
    image.imageScaling = .scaleProportionallyUpOrDown
    image.wantsLayer = true
    image.layer?.cornerRadius = 8
    image.layer?.borderWidth = 1
    image.layer?.borderColor = NSColor.separatorColor.cgColor
    image.onClick = { [weak self] in self?.openControl() }
    self.imageView = image

    let hint = NSTextField(labelWithString: "click the view for full control")
    hint.frame = NSRect(x: 10, y: 8, width: 480, height: 16)
    hint.font = .systemFont(ofSize: 10)
    hint.textColor = .secondaryLabelColor
    hint.alignment = .center

    view.addSubview(image); view.addSubview(hint)
    controller.view = view
    return makePopover(controller)
  }

  private func makePopover(_ controller: NSViewController) -> NSPopover {
    let popover = NSPopover()
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.delegate = self
    return popover
  }

  func popoverDidClose(_ notification: Notification) {
    pollTimer?.invalidate()
    pollTimer = nil
  }

  // MARK: - live preview

  private func startPolling() {
    pollTimer?.invalidate()
    refreshFrame()
    pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refreshFrame() }
    }
  }

  private func refreshFrame() {
    guard let url = ThothVncConfig.frameURL else { return }
    // URLSession.data suspends without blocking the main actor; the image
    // assignment stays MainActor-isolated, no cross-actor sending.
    Task { @MainActor [weak self] in
      guard let self,
            let (data, _) = try? await URLSession.shared.data(from: url),
            let image = NSImage(data: data) else { return }
      self.imageView?.image = image
    }
  }

  private func openControl() {
    pollTimer?.invalidate(); pollTimer = nil
    previewPopover?.performClose(nil)
    _ = ThothVncWindowController.shared.show()
  }

  // MARK: - task entry

  @objc private func submitTask() {
    guard let field else { return }
    let prompt = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty else { return }
    guard let endpoint = EdgeDesktopProfile.endpoint else {
      statusLabel?.stringValue = "edge brain not configured"
      return
    }
    BundleEnvironment.loadIfNeeded()
    guard let rawKey = getenv("THOTH_EDGE_ACCESS_KEY") else {
      statusLabel?.stringValue = "THOTH_EDGE_ACCESS_KEY unset"
      return
    }
    let key = String(cString: rawKey).trimmingCharacters(in: .whitespacesAndNewlines)
    if client == nil { client = EdgeTimelineClient(endpoint: endpoint) }
    guard let client else { statusLabel?.stringValue = "bad edge endpoint"; return }
    statusLabel?.stringValue = "Thinking…"
    Task {
      do {
        if token == nil { token = try await client.signIn(secret: key) }
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let result = try await client.thothChat(token: token, text: prompt)
        if result.mode == "reply" {
          statusLabel?.stringValue = String((result.reply ?? "done").prefix(110))
        } else if let task = result.task {
          statusLabel?.stringValue = task.status == "pending_approval"
            ? "Plan ready — approve it in Tasks" : "Working on it: \(task.title)"
        } else {
          statusLabel?.stringValue = "Working on it"
        }
        field.stringValue = ""
      } catch {
        token = nil   // next submit re-signs (expired token retry path)
        statusLabel?.stringValue = "Thoth is unreachable right now"
      }
    }
  }
}

private final class ClickableImageView: NSImageView {
  var onClick: (() -> Void)?
  override func mouseUp(with event: NSEvent) { onClick?() }
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .pointingHand)
  }
}
