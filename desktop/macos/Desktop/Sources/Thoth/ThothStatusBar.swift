import AppKit
import SwiftUI

/// Edge-profile status bar behavior: left-click opens the edge brain's VNC
/// desktop window (the Thoth popover when unconfigured, or with Option held);
/// right-click falls back to the classic app menu. Only installed when the
/// Edge Brain profile is configured — vanilla bundles keep the plain NSMenu.
@MainActor
final class ThothStatusBarController: NSObject {
  private weak var statusItem: NSStatusItem?
  private weak var menu: NSMenu?
  private let session = ThothEdgeSession()
  private let watch = ThothWatchService.shared
  private var popover: NSPopover?

  /// Rewire the button for split left/right click. `menu` stays attached for
  /// the right-click path via the standard assign-click-clear trick.
  func install(on statusItem: NSStatusItem, menu: NSMenu, button: NSStatusBarButton) {
    self.statusItem = statusItem
    self.menu = menu
    statusItem.menu = nil
    button.target = self
    button.action = #selector(clicked(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }

  @objc private func clicked(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp {
      showMenu(sender)
    } else if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
      togglePopover(sender)
    } else if !ThothVncWindowController.shared.show() {
      togglePopover(sender)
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
