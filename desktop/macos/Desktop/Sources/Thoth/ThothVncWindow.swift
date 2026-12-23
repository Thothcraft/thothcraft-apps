import AppKit
import WebKit

/// Remote control window into the edge brain's desktop: hosts noVNC (served
/// by websockify on the brain host) in a WKWebView. Configured via the bundle
/// env: `THOTH_VNC_URL` (noVNC page URL) and `THOTH_VNC_PASSWORD` (RFB
/// password, passed to noVNC as a query var so the click opens straight into
/// the session).
enum ThothVncConfig {
  /// noVNC page URL with auth/auto-connect params applied, or nil when the
  /// Edge profile isn't configured for remote desktop.
  static var pageURL: URL? {
    guard AppBuild.isNamedDevelopmentBundle else { return nil }
    BundleEnvironment.loadIfNeeded()
    guard let raw = getenv("THOTH_VNC_URL") else { return nil }
    let trimmed = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: trimmed) else { return nil }
    var items = components.queryItems ?? []
    if let password = getenv("THOTH_VNC_PASSWORD") {
      let value = String(cString: password).trimmingCharacters(in: .whitespacesAndNewlines)
      if !value.isEmpty { items.append(URLQueryItem(name: "password", value: value)) }
    }
    items.append(URLQueryItem(name: "autoconnect", value: "true"))
    items.append(URLQueryItem(name: "reconnect", value: "true"))
    items.append(URLQueryItem(name: "resize", value: "scale"))
    components.queryItems = items
    return components.url
  }

  /// PNG frame endpoint on the thoth-vnc control API (port 5901) — used by
  /// the quick panel live preview and the computer-use agent alike.
  /// `THOTH_VNC_HTTP` wins; otherwise derive host from `THOTH_VNC_URL`.
  static var frameURL: URL? {
    BundleEnvironment.loadIfNeeded()
    if let raw = getenv("THOTH_VNC_HTTP"),
       let url = URL(string: String(cString: raw)) {
      return url
    }
    guard let page = pageURL,
          var c = URLComponents(url: page, resolvingAgainstBaseURL: false)
    else { return nil }
    c.port = 5901
    c.path = "/frame.png"
    c.queryItems = [URLQueryItem(name: "scale", value: "2")]
    return c.url
  }
}

@MainActor
final class ThothVncWindowController: NSObject {
  static let shared = ThothVncWindowController()

  private var window: NSWindow?

  var isAvailable: Bool { ThothVncConfig.pageURL != nil }

  /// Whether the remote desktop window is currently on screen.
  var isShowing: Bool { window?.isVisible == true }

  /// Snapshot for the automation bridge: configured/visible/loaded URL.
  /// `alpha`/`frame` expose automation quiet-presentation parking, where the
  /// window reports visible but is ~invisible and off-screen.
  var snapshot: [String: String] {
    [
      "configured": isAvailable ? "true" : "false",
      "showing": isShowing ? "true" : "false",
      "url": window.flatMap { webView(in: $0).url?.absoluteString } ?? "",
      "alpha": window.map { String(format: "%.2f", $0.alphaValue) } ?? "",
      "frame": window.map { NSStringFromRect($0.frame) } ?? "",
      "presentation": DesktopAutomationWindowPresentation.currentMode.rawValue,
    ]
  }

  /// Show (or refocus) the remote desktop window. Returns false when no
  /// endpoint is configured so the caller can fall back to the popover.
  @discardableResult
  func show() -> Bool {
    guard let url = ThothVncConfig.pageURL else { return false }
    // A status-bar click is a real user summon: without this, an app launched
    // in automation quiet mode would park the window off-screen and nearly
    // invisible (alpha 0.04, click-through) as soon as it becomes key.
    DesktopAutomationWindowPresentation.revealForUser()
    let window = self.window ?? makeWindow()
    if webView(in: window).url == nil {
      webView(in: window).load(URLRequest(url: url))
    }
    window.makeKeyAndOrderFront(nil)
    window.center()
    NSApp.activate(ignoringOtherApps: true)
    return true
  }

  private func webView(in window: NSWindow) -> WKWebView {
    // swiftlint:disable:next force_cast
    window.contentViewController!.view as! WKWebView
  }

  private func makeWindow() -> NSWindow {
    let webView = WKWebView()
    webView.customUserAgent = nil

    let controller = NSViewController()
    controller.view = webView

    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: 1280, height: 780)),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.contentViewController = controller
    window.title = "Edge Brain Desktop"
    window.setContentSize(NSSize(width: 1280, height: 780))
    window.minSize = NSSize(width: 640, height: 420)
    window.isReleasedWhenClosed = false
    self.window = window
    return window
  }
}
