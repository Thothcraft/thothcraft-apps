/// Google Drive link — in-app OAuth consent.
///
/// Loads Google's consent screen for the Drive OAuth client (the same
/// credentials `rclone authorize` uses; the node exchanges the code for
/// the full token blob). Intercepts the loopback redirect, grabs the
/// `code` param, and pops with it — so the Drive that gets mounted is
/// whichever Google account the user signs in here, not a dev machine's.
library;

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'package:omi/ui/ui.dart';

class DriveConnectPage extends StatefulWidget {
  const DriveConnectPage({super.key});

  static const redirectPrefix = 'http://127.0.0.1:53682/';

  /// Popped when the user picks "paste token manually" instead.
  static const manualResult = 'manual';

  static final Uri _consent = Uri.https('accounts.google.com', '/o/oauth2/auth', {
    'client_id': '202264815644.apps.googleusercontent.com',
    'redirect_uri': redirectPrefix,
    'response_type': 'code',
    'scope': 'https://www.googleapis.com/auth/drive',
    'access_type': 'offline',
    'prompt': 'select_account consent',
  });

  @override
  State<DriveConnectPage> createState() => _DriveConnectPageState();
}

class _DriveConnectPageState extends State<DriveConnectPage> {
  late final WebViewController _controller;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (req) {
          if (!req.url.startsWith(DriveConnectPage.redirectPrefix)) {
            return NavigationDecision.navigate;
          }
          final uri = Uri.tryParse(req.url);
          final code = uri?.queryParameters['code'];
          if (mounted) Navigator.of(context).pop(code);
          return NavigationDecision.prevent;
        },
        onPageFinished: (_) {
          if (mounted) setState(() => _loading = false);
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame == false) return;
          if (mounted) {
            setState(() {
              _loading = false;
              _failed = true;
            });
          }
        },
      ))
      ..loadRequest(DriveConnectPage._consent);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect Google Drive')),
      body: Stack(children: [
        WebViewWidget(controller: _controller),
        if (_failed)
          ColoredBox(
            color: OmiColors.surface0,
            child: Center(
              child: TextButton(
                onPressed: () {
                  setState(() {
                    _failed = false;
                    _loading = true;
                  });
                  _controller.loadRequest(DriveConnectPage._consent);
                },
                child: const Text('Could not load — try again'),
              ),
            ),
          )
        else if (_loading)
          const ColoredBox(
              color: Colors.white, child: Center(child: CircularProgressIndicator())),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(OmiSpacing.sm),
          child: TextButton(
            onPressed: () =>
                Navigator.of(context).pop(DriveConnectPage.manualResult),
            child: const Text('Paste an rclone token instead'),
          ),
        ),
      ),
    );
  }
}
