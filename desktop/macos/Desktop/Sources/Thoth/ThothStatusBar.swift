import AppKit
import Combine
import SwiftUI

/// Edge-profile status bar behavior: hover reveals a task-input field that
/// enqueues work on the edge brain; left-click shows a small live view of the
/// edge desktop (clicking it opens the full VNC control window); Option-click
/// or unconfigured falls back to the Thoth popover; right-click keeps the
/// classic app menu. Only installed when the Edge Brain profile is configured.
@MainActor
final class ThothStatusBarController: NSObject {
  private weak var statusItem: NSStatusItem?
  private weak var menu: NSMenu?
  private let session = ThothEdgeSession()
  private let watch = ThothWatchService.shared
  private var popover: NSPopover?
  private var hoverWork: DispatchWorkItem?
  private var baseImage: NSImage?
  private var presenceWatch: AnyCancellable?

  /// Rewire the button for split left/right click + hover. `menu` stays
  /// attached for the right-click path via the standard assign-click-clear
  /// trick; hover tracking reveals the quick panel (task field + live view).
  func install(on statusItem: NSStatusItem, menu: NSMenu, button: NSStatusBarButton) {
    self.statusItem = statusItem
    self.menu = menu
    statusItem.menu = nil
    button.target = self
    button.action = #selector(clicked(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    button.addTrackingArea(NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil))
    hoverButton = button
    baseImage = button.image
    session.start()
    presenceWatch = session.$presence.removeDuplicates().sink { [weak self] state in
      self?.show(state)
    }
  }

  /// One persistent icon; the five presence states are a small badge on the
  /// existing template mark, never extra menu-bar items.
  private func show(_ state: ThothPresence) {
    guard let button = hoverButton else { return }
    button.toolTip = "Thoth · \(state.label)"
    button.setAccessibilityValue(state.label)
    guard let base = baseImage, let color = Self.badgeColor(state) else {
      button.image = baseImage
      return
    }
    let size = base.size
    let badged = NSImage(size: size, flipped: false) { rect in
      base.draw(in: rect)
      let d = max(5, size.height * 0.36)
      let dot = NSRect(x: rect.maxX - d, y: rect.minY, width: d, height: d)
      NSColor.windowBackgroundColor.setFill()
      NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
      color.setFill()
      NSBezierPath(ovalIn: dot).fill()
      return true
    }
    badged.isTemplate = false
    button.image = badged
  }

  /// What Thoth is doing, in one line: the task needing the owner first, then
  /// the running one, else the presence label.
  private func activityLine() -> String {
    let tasks = session.thothTasks
    if let t = tasks.first(where: { $0.status == "pending_approval" || $0.status == "waiting" }) {
      return "Needs you: \(t.title)"
    }
    if let t = tasks.first(where: { $0.status == "running" }) { return t.title }
    return session.presence.label
  }

  /// Available is the quiet default: no badge.
  static func badgeColor(_ state: ThothPresence) -> NSColor? {
    switch state {
    case .available: return nil
    case .working: return .systemBlue
    case .listening: return .systemGreen
    case .attention: return .systemOrange
    case .disconnected: return .systemGray
    }
  }

  private weak var hoverButton: NSStatusBarButton?

  // Tracking-area callbacks: a short dwell keeps casual passes from flashing
  // the panel; exiting before it fires cancels the pending show.
  @objc func mouseEntered(_ event: NSEvent) {
    let work = DispatchWorkItem { [weak self] in
      guard let self, let button = self.hoverButton else { return }
      if ThothQuickPanelController.shared.isAvailable {
        ThothQuickPanelController.shared.showInput(relativeTo: button, activity: self.activityLine())
      }
    }
    hoverWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
  }

  @objc func mouseExited(_ event: NSEvent) {
    hoverWork?.cancel()
    hoverWork = nil
  }

  private func showQuickPanel(_ sender: NSStatusBarButton) {
    if ThothQuickPanelController.shared.isAvailable {
      ThothQuickPanelController.shared.showPreview(relativeTo: sender)
    } else {
      togglePopover(sender)
    }
  }

  @objc private func clicked(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp {
      showMenu(sender)
    } else if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
      togglePopover(sender)
    } else {
      showQuickPanel(sender)
    }
  }

  private func showMenu(_ sender: NSStatusBarButton) {
    guard let statusItem, let menu else { return }
    statusItem.menu = menu
    sender.performClick(nil)
    statusItem.menu = nil
  }

  private func togglePopover(_ sender: NSStatusBarButton) {
    if let popover, popover.isShown {
      popover.performClose(nil)
      return
    }
    // Same user-summon rule as the VNC window: quiet presentation would
    // otherwise park the popover window off-screen and click-through.
    DesktopAutomationWindowPresentation.revealForUser()
    let popover = popover ?? makePopover()
    session.start()
    popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeKey()
  }

  private func makePopover() -> NSPopover {
    let controller = NSHostingController(
      rootView: ThothPopoverView(
        session: session,
        watch: watch,
        openApp: { [weak self] in self?.openMainApp() },
        openSettings: { [weak self] in self?.openSettings() }
      ))
    let popover = NSPopover()
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.animates = true
    self.popover = popover
    return popover
  }

  private func openMainApp() {
    popover?.performClose(nil)
    (NSApp.delegate as? AppDelegate)?.openMainAppWindow()
  }

  private func openSettings() {
    popover?.performClose(nil)
    (NSApp.delegate as? AppDelegate)?.openMainAppWindow()
  }
}
