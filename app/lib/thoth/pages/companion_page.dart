// Hosts the bundled Thoth workspace on the phone.
// Relays approved operations to Edge Brain and the paired wearable links.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/thoth/buds_link.dart';
import 'package:omi/thoth/fleet_pill.dart';
import 'package:omi/thoth/thoth_gateway.dart';
import 'package:omi/thoth/watch_link.dart';
import 'package:omi/ui/components/omi_spinner.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// The WebView only renders packaged resources. API credentials stay in Dart.
class CompanionPage extends StatefulWidget {
  const CompanionPage({super.key, this.initial = 'timeline', this.details});

  final String initial;
  final Widget? details;

  @override
  State<CompanionPage> createState() => _CompanionPageState();
}

class _CompanionPageState extends State<CompanionPage> {
  late final WebViewController _web;
  final _watch = WatchImuLink.instance;
  String? _applied;
  String? _failure;
  late String _id;
  bool _details = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  bool _ready = false;

  Future<void> _start() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _id = prefs.getString('thoth.companion.id') ?? const Uuid().v4();
      await prefs.setString('thoth.companion.id', _id);
      if (!mounted) return;
      _web = WebViewController();
      await _web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final url = Uri.tryParse(request.url);
            return url?.scheme == 'file' && url!.path.endsWith('/assets/companion/native.html')
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onWebResourceError: (error) {
            if (mounted && error.isForMainFrame == true) setState(() => _failure = 'Could not load the workspace.');
          },
        ),
      );
      await _web.addJavaScriptChannel(
        'ThothBridge',
        onMessageReceived: (message) => unawaited(_handle(message.message)),
      );
      await _web.loadFlutterAsset('assets/companion/native.html');
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _failure = 'Could not start the workspace.');
    }
  }

  Future<void> _handle(String message) async {
    if (!mounted || message.length > 100000) return;
    final data = jsonDecode(message) as Map<String, dynamic>;
    final number = data['id'] as int;
    final args = data['payload'] as Map<String, dynamic>;
    Object? result;
    String? error;
    try {
      switch (data['kind']) {
        case 'ready':
          result = {'kind': 'phone', 'name': 'Phone', 'id': _id, 'initial': widget.initial};
          break;
        case 'request':
          args['device_id'] = _id;
          final sync = args['action'] == 'sync' || args['action'] == 'join';
          if (sync) {
            final linked = context.read<DeviceProvider>().connectedDevice;
            args['data']['connected'] = [
              if (_watch.connected) 'watch',
              if (BudsLink.instance.connected) 'earbuds',
              if (linked != null && linked.type == DeviceType.omi) 'necklace',
            ];
          }
          final state = await ThothGateway.call('companion', body: args);
          if (sync && state['watch'] is Map) await _restore(state);
          result = state;
          break;
        case 'google':
          final uri = Uri.parse(args['url'] as String);
          if (uri.origin != 'https://accounts.google.com' ||
              !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            throw StateError('Cannot open Google sign-in');
          }
          break;
        case 'pair':
          openCompanionDevice(context, args['target'] as String);
          break;
        case 'alert':
        case 'test':
          await _watch.showThoth(data['kind'] == 'test' ? 'Watch connected' : args['text'] as String);
          break;
        case 'advanced':
          if (widget.details != null) {
            setState(() => _details = true);
          } else {
            Navigator.maybePop(context);
          }
          break;
        default:
          throw StateError('Unknown workspace command');
      }
    } catch (exception) {
      error = exception is StateError ? exception.message : 'Could not complete this action. Check the connection.';
    }
    if (mounted) {
      await _web.runJavaScript('window.thothReply($number,${jsonEncode(result)},${jsonEncode(error)})');
    }
  }

  Future<void> _restore(Map<String, dynamic> state) async {
    if (!_watch.connected) {
      _applied = null;
      return;
    }
    final prefs = state['watch'] as Map;
    final key = '${_watch.peripheralUuid}:${jsonEncode(prefs)}';
    if (_applied == key) return;
    try {
      await _watch.applyStyle(prefs['face'] as int, prefs['color'] as String, prefs['apps'] as int);
      _applied = key;
    } catch (_) {
      // Older firmware can still stream motion and receive ANS notifications.
      state['watchError'] = 'Watch style pending. Check pairing and update PineTime firmware.';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_details && widget.details != null) {
      return Column(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(onPressed: () => setState(() => _details = false), child: Text(context.l10n.goBack)),
          ),
          Expanded(child: widget.details!),
        ],
      );
    }
    if (_failure != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_failure!),
            if (widget.details != null)
              TextButton(onPressed: () => setState(() => _details = true), child: Text(context.l10n.back)),
          ],
        ),
      );
    }
    if (!_ready) return const Center(child: OmiSpinner());
    return WebViewWidget(controller: _web);
  }
}
