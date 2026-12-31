/// Google consent is handled by Edge Brain on the Thoth profile.
library;

import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/settings/apple_health_detail_page.dart';
import 'package:omi/services/integrations/apple_health_service.dart';
import 'package:omi/thoth/integrations/google.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/thoth/pages/companion_page.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/other/temp.dart';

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
        return AppleHealthService().isAvailable && SharedPreferencesUtil().getBool('apple_health_connected');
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
              child: Image.asset(
                app.logoPath!,
                width: 36,
                height: 36,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Icon(app.icon, color: app.iconColor),
              ),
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
          : Text(
              connected ? 'Connected' : 'Connect',
              style: OmiType.footnote.copyWith(
                color: connected ? OmiColors.success : OmiColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
      onTap: () => connected ? _disconnect(app) : _connect(app),
    );
  }

  @override
  Widget build(BuildContext context) {
    final edge = Env.profile == AppEnvironmentProfile.thoth;
    return Scaffold(
      appBar: AppBar(leading: const OmiBackButton(), title: Text(context.l10n.integrations)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.lg),
          children: [
            const SizedBox(height: OmiSpacing.sm),
            for (final app in IntegrationApp.values)
              // appleHealth is iOS/macOS-only — hide the dead tile on
              // Android instead of erroring on tap.
              if (app == IntegrationApp.appleHealth ? AppleHealthService().isAvailable : !edge) _tile(app),
            if (edge)
              ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: Text(context.l10n.syncGoogleAccount, style: OmiType.body),
                subtitle: Text('Edge Brain', style: OmiType.caption),
                trailing: Icon(Icons.chevron_right, color: OmiColors.textTertiary, size: 20),
                onTap: () => routeToPage(
                  context,
                  Scaffold(
                    appBar: AppBar(title: Text(context.l10n.integrations)),
                    body: const SafeArea(child: CompanionPage(initial: 'more')),
                  ),
                ),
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
