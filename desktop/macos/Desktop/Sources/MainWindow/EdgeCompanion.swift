// Hosts the shared Thoth workspace in the main window and menu bar.
// Keeps authentication in Swift and limits the bridge to packaged content.

import AppKit
import SwiftUI
import WebKit

/// One in-memory Edge login for the window and the status item.
@MainActor
final class EdgeStatus: NSObject, ObservableObject {
  static let shared = EdgeStatus()
  @Published var token = ""
  private var item: NSStatusItem?
  private let popover = NSPopover()

  static func installForEdgeProfile() -> Bool {
    guard let endpoint = EdgeDesktopProfile.endpoint else { return false }
    shared.install(endpoint: endpoint)
    return true
  }

  private func install(endpoint: String) {
    guard item == nil, let client = EdgeTimelineClient(endpoint: endpoint) else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "bubble.left", accessibilityDescription: "Thoth")
    item.button?.toolTip = "Thoth"
    item.button?.target = self
    item.button?.action = #selector(toggle)
    self.item = item
    popover.behavior = .transient
    popover.contentViewController = NSHostingController(rootView: EdgeStatusView(session: self, client: client))
  }

  @objc private func toggle() {
    guard let button = item?.button else { return }
    if popover.isShown {
      popover.performClose(nil)
    } else {
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
  }

  func openWindow() {
    popover.performClose(nil)
    NSApp.activate(ignoringOtherApps: true)
    AppDelegate.openMainWindow?()
  }
}

private struct EdgeStatusView: View {
  @ObservedObject var session: EdgeStatus
  let client: EdgeTimelineClient

  var body: some View {
    VStack(spacing: 0) {
      if session.token.isEmpty {
        Button("Sign in to Edge Brain") { session.openWindow() }
      } else {
        EdgeCompanion(client: client, token: session.token, compact: true) { session.openWindow() }
          .id(session.token)
      }
    }
    .frame(width: 380, height: session.token.isEmpty ? 100 : 530)
  }
}

struct EdgeCompanion: NSViewRepresentable {
  let client: EdgeTimelineClient
  let token: String
  var compact = false
  let showDetails: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(context.coordinator, name: "ThothBridge")
    let view = WKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = context.coordinator
    if let page = Bundle.resourceBundle.url(forResource: "native", withExtension: "html") {
      view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    } else {
      view.loadHTMLString("<p>Workspace assets missing. Rebuild the app resources.</p>", baseURL: nil)
    }
    return view
  }

  func updateNSView(_ view: WKWebView, context: Context) {}

  static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
    view.configuration.userContentController.removeScriptMessageHandler(forName: "ThothBridge")
    view.stopLoading()
  }

  @MainActor
  final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let parent: EdgeCompanion
    let deviceID: String

    init(_ parent: EdgeCompanion) {
      self.parent = parent
      let key = "ThothCompanionIdentifier"
      let id = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
      UserDefaults.standard.set(id, forKey: key)
      deviceID = id
      super.init()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
      let allowed = action.request.url == Bundle.resourceBundle.url(forResource: "native", withExtension: "html")
      decisionHandler(allowed || action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard message.frameInfo.isMainFrame, let web = message.webView,
        let raw = message.body as? String, raw.utf8.count <= 100000,
        let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
        let id = json["id"] as? Int, let kind = json["kind"] as? String,
        var args = json["payload"] as? [String: Any] else { return }
      Task { @MainActor [weak web] in
        var result: Any = NSNull()
        var failure: Any = NSNull()
        do {
          switch kind {
          case "ready":
            result = ["id": deviceID, "kind": "pc", "name": Host.current().localizedName ?? "Mac",
                      "initial": parent.compact ? "tasks" : "timeline", "compact": parent.compact] as [String: Any]
          case "request":
            args["device_id"] = deviceID
            let body = try JSONSerialization.data(withJSONObject: args)
            let reply = try await parent.client.companion(token: parent.token, body: body)
            result = try JSONSerialization.jsonObject(with: reply)
          case "advanced":
            parent.showDetails()
          case "google":
            guard let rawURL = args["url"] as? String, let url = URL(string: rawURL),
              url.scheme == "https", url.host == "accounts.google.com",
              NSWorkspace.shared.open(url) else { throw EdgeTimelineClient.Failure.malformedResponse }
          default:
            throw EdgeTimelineClient.Failure.malformedResponse
          }
        } catch {
          failure = error.localizedDescription
        }
        guard let web else { return }
        _ = try? await web.callAsyncJavaScript("window.thothReply(i, data, error)",
          arguments: ["i": id, "data": result, "error": failure], in: nil, contentWorld: .page)
      }
    }
  }
}
