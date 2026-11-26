/// Integrations — thothcraft edition.
///
/// The omi-era catalog (Brain-proxied OAuth, app marketplace, MCP
/// servers, task managers) is gone: Brain has no Google OAuth client and
/// served 405s for all of it. What remains works end-to-end:
///
/// - Google Calendar / Gmail: the grant lives on the phone — the app
///   asks for incremental scopes on the signed-in Google account, fetches
///   directly from Google's APIs, and posts to Brain ``/v1/activity``.
/// - Google Drive: hosted on Room1 (rclone mount) — links to the node's
///   integration card.
/// - Apple Health: device-local (HealthKit), unchanged.
library;

import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/settings/apple_health_detail_page.dart';
import 'package:omi/services/integrations/apple_health_service.dart';
import 'package:omi/thoth/integrations/google.dart';
import 'package:omi/thoth/pages/room1_device_page.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/other/temp.dart';
import 'package:provider/provider.dart';

enum IntegrationApp { appleHealth, googleCalendar, gmail }

extension IntegrationAppExtension on IntegrationApp {
  String get displayName {
    switch (this) {
      case IntegrationApp.googleCalendar:
        return 'Google Calendar';
      case IntegrationApp.gmail:
        return 'Gmail';
      case IntegrationApp.appleHealth:
        return 'Apple Health';
    }
  }

  /// Name shown in the disconnect confirmation. Gmail and Google Calendar share a
  /// single Google grant, so disconnecting either one drops both.
  String get disconnectDisplayName {
    switch (this) {
      case IntegrationApp.gmail:
      case IntegrationApp.googleCalendar:
        return 'Gmail and Google Calendar';
      case IntegrationApp.appleHealth:
        return displayName;
    }
  }

  String get key {
    switch (this) {
      case IntegrationApp.googleCalendar:
        return 'google_calendar';
      case IntegrationApp.gmail:
        return 'gmail';
      case IntegrationApp.appleHealth:
        return 'apple_health';
    }
  }

  String? get logoPath {
    switch (this) {
      case IntegrationApp.googleCalendar:
        return 'assets/integration_app_logos/google-calendar.png';
      case IntegrationApp.gmail:
        return 'assets/integration_app_logos/gmail-logo.jpeg';
      case IntegrationApp.appleHealth:
        return 'assets/integration_app_logos/apple-health-logo.png';
    }
  }

  IconData get icon {
    switch (this) {
      case IntegrationApp.googleCalendar:
        return Icons.calendar_today;
      case IntegrationApp.gmail:
        return Icons.mail;
      case IntegrationApp.appleHealth:
        return Icons.favorite;
    }
  }

  Color get iconColor {
    switch (this) {
      case IntegrationApp.googleCalendar:
        return const Color(0xFF4285F4); // omi-ux-allow: color-literal -- third-party brand colour
      case IntegrationApp.gmail:
        return const Color(0xFFEA4335); // omi-ux-allow: color-literal -- third-party brand colour
      case IntegrationApp.appleHealth:
        return const Color(0xFFFF2D55); // omi-ux-allow: color-literal -- third-party brand colour
    }
  }

  bool get isAvailable => true;
}

class IntegrationsPage extends StatefulWidget {
  const IntegrationsPage({super.key});

  @override
  State<IntegrationsPage> createState() => _IntegrationsPageState();
}

class _IntegrationsPageState extends State<IntegrationsPage> {
  bool _busy = false;
  String? _error;

  bool _connected(IntegrationApp app) {
    switch (app) {
      case IntegrationApp.googleCalendar:
        return GoogleIntegration.instance.calendarConnected;
      case IntegrationApp.gmail:
        return GoogleIntegration.instance.gmailConnected;
      case IntegrationApp.appleHealth:
        return AppleHealthService().isAvailable &&
            SharedPreferencesUtil().getBool('apple_health_connected');
    }
  }

  Future<void> _connect(IntegrationApp app) async {
    if (app == IntegrationApp.appleHealth) {
      if (!AppleHealthService().isAvailable) {
        setState(() => _error = 'Apple Health is not available on this device');
        return;
      }
      await routeToPage(context, const AppleHealthDetailPage());
      if (mounted) setState(() {});
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = app == IntegrationApp.googleCalendar
          ? await GoogleIntegration.instance.connectCalendar()
          : await GoogleIntegration.instance.connectGmail();
      if (!ok) setState(() => _error = 'Google sign-in or consent was cancelled');
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect(IntegrationApp app) async {
    if (app == IntegrationApp.googleCalendar) {
      await GoogleIntegration.instance.disconnectCalendar();
    } else if (app == IntegrationApp.gmail) {
      await GoogleIntegration.instance.disconnectGmail();
    }
    if (mounted) setState(() {});
  }

  Widget _tile(IntegrationApp app) {
    final connected = _connected(app);
    return ListTile(
      leading: app.logoPath != null
          ? ClipRRect(
              borderRadius: OmiRadius.smAll,
              child: Image.asset(app.logoPath!, width: 36, height: 36, fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Icon(app.icon, color: app.iconColor)),
            )
          : Icon(app.icon, color: app.iconColor),
      title: Text(app.displayName, style: OmiType.body),
      subtitle: Text(
        app == IntegrationApp.appleHealth
            ? (connected ? 'syncing from HealthKit' : 'device-local')
            : app == IntegrationApp.gmail
                ? 'recent subjects into the timeline'
                : 'next 7 days into the timeline',
        style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
      ),
      trailing: _busy
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : Text(connected ? 'Connected' : 'Connect',
              style: OmiType.footnote.copyWith(
                  color: connected ? OmiColors.success : OmiColors.textPrimary,
                  fontWeight: FontWeight.w600)),
      onTap: () => connected ? _disconnect(app) : _connect(app),
    );
  }

  @override
  Widget build(BuildContext context) {
    final room = context.watch<RoomProvider>();
    return Scaffold(
      appBar: AppBar(leading: const OmiBackButton(), title: const Text('Integrations')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.lg),
          children: [
            const SizedBox(height: OmiSpacing.sm),
            for (final app in IntegrationApp.values)
              // appleHealth is iOS/macOS-only — hide the dead tile on
              // Android instead of erroring on tap.
              if (app != IntegrationApp.appleHealth ||
                  AppleHealthService().isAvailable)
                _tile(app),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: OmiSpacing.xs),
              child: Divider(color: OmiColors.border, thickness: 1),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text('Google Drive', style: OmiType.body),
              subtitle: Text(
                room.isConfigured
                    ? 'mounted on Room1 — task workspace can live inside it'
                    : 'set up Room1 to mount Drive on the room node',
                style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
              ),
              trailing: Icon(Icons.chevron_right, color: OmiColors.textTertiary, size: 20),
              onTap: () => routeToPage(context, const Room1DevicePage()),
            ),
            if (_error != null) ...[
              const SizedBox(height: OmiSpacing.md),
              Text(_error!, style: OmiType.caption.copyWith(color: OmiColors.danger)),
            ],
            const SizedBox(height: OmiSpacing.lg),
          ],
        ),
      ),
    );
  }
}
