import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:omi/thoth/integrations/google.dart';
import 'package:omi/thoth/thoth_gateway.dart';
import 'package:url_launcher/url_launcher.dart';

// Compatibility for older conversation detail links.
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
        return const Color(
          0xFF4285F4,
        ); // omi-ux-allow: color-literal -- third-party brand colour
      case IntegrationApp.gmail:
        return const Color(
          0xFFEA4335,
        ); // omi-ux-allow: color-literal -- third-party brand colour
      case IntegrationApp.appleHealth:
        return const Color(
          0xFFFF2D55,
        ); // omi-ux-allow: color-literal -- third-party brand colour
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
  List<Map>? providers;
  String? error;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final data = await ThothGateway.call('integrations');
      if (mounted)
        setState(() {
          providers = (data['providers'] as List).cast<Map>();
          error = null;
        });
    } catch (_) {
      if (mounted) setState(() => error = 'Could not reach your Brain.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Integrations')),
    body: RefreshIndicator(
      onRefresh: refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (error != null)
            ListTile(
              title: Text(error!),
              trailing: TextButton(
                onPressed: refresh,
                child: const Text('Retry'),
              ),
            )
          else if (providers == null)
            const LinearProgressIndicator(),
          for (final p in providers ?? <Map>[])
            ListTile(
              key: ValueKey('provider_${p["id"]}'),
              minVerticalPadding: 14,
              leading: Icon(
                const {
                  'google': Icons.cloud_outlined,
                  'obsidian': Icons.notes_outlined,
                  'microsoft': Icons.grid_view_outlined,
                  'github': Icons.code,
                  'overleaf': Icons.article_outlined,
                }[p['id']],
              ),
              title: Text(p['title']),
              subtitle: Text(
                p['active'] != ''
                    ? p['active']
                    : p['configured'] == false
                    ? 'Setup required'
                    : p['local']
                    ? 'Select folder'
                    : 'Not connected',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => _ProviderPage(p)));
                if (mounted) await refresh();
              },
            ),
        ],
      ),
    ),
  );
}

class _ProviderPage extends StatefulWidget {
  const _ProviderPage(this.provider);
  final Map provider;
  @override
  State<_ProviderPage> createState() => _ProviderState();
}

class _ProviderState extends State<_ProviderPage> {
  late Map p = widget.provider;
  String get id => p['id'];
  bool busy = false;
  String? error;
  String? deviceCode;
  String? deviceUrl;
  List? files;
  HttpServer? listener;
  @override
  void dispose() {
    listener?.close(force: true);
    super.dispose();
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await operation();
    } catch (_) {
      if (mounted)
        setState(
          () => error = 'Could not complete this request. Check the connection and try again.',
        );
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          deviceCode = null;
          deviceUrl = null;
        });
    }
  }

  Future<void> open(String value) async {
    final uri = Uri.parse(value);
    if (!(uri.scheme == 'https' ||
            (id == 'obsidian' &&
                uri.scheme == 'obsidian' &&
                uri.host == 'open')) ||
        !await launchUrl(uri, mode: LaunchMode.externalApplication))
      throw StateError('Unable to open');
  }

  Future<Map> action(
    String name, {
    String? account,
    String? state,
    String? collection,
  }) => ThothGateway.call(
    'integrations/$id',
    body: {
      'action': name,
      if (account != null) 'account': account,
      if (state != null) 'state': state,
      if (collection != null) 'collection': collection,
    },
  );

  void update(Map catalog) {
    if (mounted)
      setState(() {
        files = null;
        p = (catalog['providers'] as List).firstWhere((v) => v['id'] == id);
      });
  }

  Future<void> connectGoogle() async {
    final req = await ThothGateway.call('integrations/google/start', body: {});
    if (!mounted) return;
    final redirect = Uri.parse(req['redirect_uri']);
    if (redirect.scheme != 'http' ||
        redirect.path != '/' ||
        redirect.host != '127.0.0.1' ||
        redirect.port != 53682 ||
        Uri.parse(req['auth_url']).origin != 'https://accounts.google.com')
      throw StateError('Consent configuration');
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      redirect.port,
    );
    listener = server;
    try {
      await open(req['auth_url']);
      final result = Completer<String>();
      server.listen((incoming) async {
        final args = incoming.uri.queryParameters;
        final valid =
            incoming.method == 'GET' &&
            incoming.uri.path == '/' &&
            args['state'] == req['state'];
        incoming.response.statusCode = valid ? 200 : 400;
        incoming.response.write(
          valid ? 'Return to Thothcraft to finish.' : 'Invalid request.',
        );
        await incoming.response.close();
        if (valid && !result.isCompleted) result.complete(args['code'] ?? '');
      });
      final code = await result.future.timeout(const Duration(minutes: 5));
      if (code.isEmpty || !mounted) return;
      await ThothGateway.call(
        'integrations/google/code',
        body: {'code': code, 'state': req['state']},
      );
    } finally {
      await server.close(force: true);
      listener = null;
    }
  }

  Future<void> connect() async {
    if (id == 'google') {
      await connectGoogle();
    } else {
      final req = await action('start');
      if (!mounted) return;
      setState(() {
        deviceCode = req['code'];
        deviceUrl = req['url'];
      });
      var delay = req['interval'] as int;
      while (mounted) {
        await Future<void>.delayed(Duration(seconds: delay));
        if (!mounted) return;
        final status = await action('poll', state: req['state']);
        if (status['connected'] == true) break;
        delay = status['interval'] as int;
      }
    }
    if (mounted) update(await ThothGateway.call('integrations'));
  }

  @override
  Widget build(BuildContext context) {
    final sync = GoogleIntegration.instance;
    final local = p['local'] as bool;
    final accounts = p['accounts'] as List;
    final collections =
        p['collections'] as List? ??
        const [
          {'id': 'files', 'name': 'Browse files'},
        ];
    return Scaffold(
      appBar: AppBar(title: Text(p['title']), actions: [
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: busy ? null : () => run(() async {
          update(await ThothGateway.call('integrations'));
        })),
      ]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 40),
        children: [
          Text(p['description'], style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 16),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (local && accounts.isEmpty)
            const Text('No matching folders found.'),
          for (final account in accounts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(account),
              leading: Icon(
                account == p['active']
                    ? Icons.check_circle_outline
                    : Icons.radio_button_unchecked,
              ),
              onTap: busy
                  ? null
                  : () => run(
                      () async =>
                          update(await action('select', account: account)),
                    ),
              trailing: local && account != p['active']
                  ? null
                  : IconButton(
                      tooltip: 'Disconnect',
                      icon: const Icon(Icons.link_off),
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              final confirm = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: Text('Disconnect $account?'),
                                  content: local ? const Text('Your folder and files will stay on the Brain.') : null,
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const Text('Cancel'),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: const Text('Disconnect'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm == true && mounted)
                                update(
                                  await action('remove', account: account),
                                );
                            }),
                    ),
            ),
          if (!local && p['configured'] == true)
            OutlinedButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add account'),
              onPressed: busy ? null : () => run(connect),
            ),
          if (!local && p['configured'] == false)
            Text(
              'Configure the ${p["title"]} OAuth client on your Brain to connect an account.',
            ),
          if (deviceCode != null) ...[
            SelectableText(
              deviceCode!,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            TextButton(
              onPressed: () async {
                try {
                  await open(deviceUrl!);
                } catch (_) {
                  if (mounted)
                    setState(() => error = 'Unable to open sign-in.');
                }
              },
              child: const Text('Enter code in browser'),
            ),
          ],
          if (p['active'] != '') ...[
            const Divider(height: 32),
            Text(
              'Browse in Thothcraft',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final item in collections)
                  ActionChip(
                    label: Text(item['name']),
                    onPressed: busy
                        ? null
                        : () => run(() async {
                            setState(() => files = null);
                            final rows = await action(
                              'resources',
                              account: p['active'],
                              collection: item['id'],
                            );
                            if (mounted) setState(() => files = rows['items']);
                          }),
                  ),
              ],
            ),
          ],
          if (files?.isEmpty == true) const Text('No items found.'),
          for (final file in files ?? [])
            ListTile(
              title: Text(file['name']),
              onTap: () => run(() => open(file['url'])),
            ),
          if (id == 'google') ...[
            const Divider(height: 32),
            Text(
              'Phone timeline',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final calendar in [true, false])
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(calendar ? 'Google Calendar' : 'Gmail'),
                value: calendar ? sync.calendarConnected : sync.gmailConnected,
                onChanged: busy
                    ? null
                    : (value) => run(() async {
                        if (!value) {
                          await (calendar
                              ? sync.disconnectCalendar()
                              : sync.disconnectGmail());
                        } else if (!await (calendar
                            ? sync.connectCalendar()
                            : sync.connectGmail()))
                          throw StateError('Consent required');
                      }),
              ),
          ],
          const Divider(height: 32),
          Text(
            'Open in browser',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final link in p['services'])
                ActionChip(
                  label: Text(link['name']),
                  onPressed: busy ? null : () => run(() => open(link['url'])),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
