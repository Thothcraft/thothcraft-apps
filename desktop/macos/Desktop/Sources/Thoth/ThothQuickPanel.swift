import AppKit

/// Edge status-item quick panel. Hovering the menubar icon (or clicking it)
/// reveals a compact desk: a task field that enqueues work on the edge
/// brain's local-tasks agent, plus a small live preview of the edge desktop
/// (PNG stream from the thoth-vnc control API). Clicking the preview opens
/// the full noVNC control window via ThothVncWindowController.
@MainActor
final class ThothQuickPanelController: NSObject, NSPopoverDelegate {
  static let shared = ThothQuickPanelController()

  private var popover: NSPopover?
  private var field: NSTextField?
  private var statusLabel: NSTextField?
  private var imageView: ClickableImageView?
  private var pollTimer: Timer?
  private var client: EdgeTimelineClient?
  private var token: String?

  /// The panel is useful when either half is configured.
  var isAvailable: Bool {
    ThothVncConfig.frameURL != nil || EdgeDesktopProfile.endpoint != nil
  }

  func show(relativeTo button: NSStatusBarButton) {
    if popover == nil { popover = makePopover() }
    guard let popover, !popover.isShown else { return }
    // Hover/click on the status item is a real user summon.
    DesktopAutomationWindowPresentation.revealForUser()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    startPolling()
  }

  // MARK: - popover

  private func makePopover() -> NSPopover {
    let controller = NSViewController()
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 330))

    let field = NSTextField(frame: NSRect(x: 12, y: 298, width: 476, height: 24))
    field.placeholderString = "Ask the desktop agent…  (⏎ runs it on the edge brain)"
    field.font = .systemFont(ofSize: 12)
    field.bezelStyle = .roundedBezel
    field.target = self
    field.action = #selector(submitTask)
    self.field = field

    let status = NSTextField(labelWithString: "")
    status.frame = NSRect(x: 12, y: 276, width: 476, height: 16)
    status.font = .systemFont(ofSize: 10)
    status.textColor = .secondaryLabelColor
    self.statusLabel = status

    let image = ClickableImageView(frame: NSRect(x: 10, y: 34, width: 480, height: 236))
    image.imageScaling = .scaleProportionallyUpOrDown
    image.wantsLayer = true
    image.layer?.cornerRadius = 8
    image.layer?.borderWidth = 1
    image.layer?.borderColor = NSColor.separatorColor.cgColor
    image.onClick = { [weak self] in self?.openControl() }
    self.imageView = image

    let hint = NSTextField(labelWithString: "click the view for full control")
    hint.frame = NSRect(x: 10, y: 12, width: 480, height: 16)
    hint.font = .systemFont(ofSize: 10)
    hint.textColor = .secondaryLabelColor
    hint.alignment = .center

    view.addSubview(field); view.addSubview(status)
    view.addSubview(image); view.addSubview(hint)
    controller.view = view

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
    popover?.performClose(nil)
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
    statusLabel?.stringValue = "queuing…"
    Task {
      do {
        if token == nil { token = try await client.signIn(secret: key) }
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let taskId = try await client.runTask(token: token, prompt: prompt, inputNames: [])
        statusLabel?.stringValue = "queued · task \(taskId)"
        field.stringValue = ""
      } catch {
        token = nil   // next submit re-signs (expired token retry path)
        statusLabel?.stringValue = "could not reach the edge brain"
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
