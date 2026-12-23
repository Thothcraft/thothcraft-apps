import AppKit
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
  }

  private weak var hoverButton: NSStatusBarButton?

  // Tracking-area callbacks: a short dwell keeps casual passes from flashing
  // the panel; exiting before it fires cancels the pending show.
  @objc func mouseEntered(_ event: NSEvent) {
    let work = DispatchWorkItem { [weak self] in
      guard let self, let button = self.hoverButton else { return }
      if ThothQuickPanelController.shared.isAvailable {
        ThothQuickPanelController.shared.showInput(relativeTo: button)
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
