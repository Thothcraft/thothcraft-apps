import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/core/app_shell.dart';
import 'package:omi/providers/auth_provider.dart';
import 'package:omi/services/auth_service.dart';
import 'package:omi/services/onboarding_sync_runtime.dart';
import 'package:omi/utils/auth/clear_user_state.dart';
import 'package:omi/thoth/pages/file_index.dart';
import 'package:url_launcher/url_launcher.dart';

const _ink = Color(0xff201f1b);
const _copper = Color(0xffffb691);

class CraftSignIn extends StatelessWidget {
  const CraftSignIn({super.key});
  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthenticationProvider>();
    return CraftFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Image.asset('assets/images/thoth-mark.png', width: 76, height: 76),
          const SizedBox(height: 22),
          const Text(
            'Thothcraft',
            style: TextStyle(
              fontSize: 36,
              letterSpacing: -1.4,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Sign in with the Google account you use for your Edge Brain.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 30),
          FilledButton.icon(
            icon: const Icon(Icons.login),
            onPressed: auth.loading ? null : () => auth.onGoogleSignIn(() {}),
            label: Text(auth.loading ? 'Signing in…' : 'Continue with Google'),
          ),
        ],
      ),
    );
  }
}

class CraftFrame extends StatelessWidget {
  const CraftFrame({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        seedColor: _copper,
        brightness: Brightness.dark,
      ).copyWith(primary: _copper, surface: _ink),
      scaffoldBackgroundColor: _ink,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
    ),
    child: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(26),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

class CraftSetup extends StatefulWidget {
  const CraftSetup({super.key, this.review = false});
  final bool review;
  @override
  State<CraftSetup> createState() => _CraftSetupState();
}

class _CraftSetupState extends State<CraftSetup> {
  int step = 0;
  bool busy = false;
  String? error;
  final prefs = SharedPreferencesUtil();
  late final String uid = prefs.uid;
  late bool consent = prefs.aiConsentGiven;
  late bool save = prefs.getBool('thoth.timelineSpeech.$uid');
  bool notify = false, nearby = false;
  Future<void> finish() async {
    if (busy || !consent || uid.isEmpty || prefs.uid != uid) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final permissions = [
        if (notify) Permission.notification,
        if (nearby) ...[Permission.bluetoothScan, Permission.bluetoothConnect],
      ];
      if (permissions.isNotEmpty) await permissions.request();
      if (!mounted || prefs.uid != uid) return;
      if (!widget.review &&
          !await OnboardingSyncRuntime.enqueue(completed: true))
        throw StateError('save');
      if (!mounted || prefs.uid != uid) return;
      if (!await prefs.saveBool('thoth.timelineSpeech.$uid', save))
        throw StateError('save');
      if (!mounted || prefs.uid != uid) return;
      if (widget.review) {
        Navigator.pop(context);
        return;
      }
      prefs.aiConsentGiven = true;
      prefs.permissionsCompleted = true;
      prefs.onboardingCompleted = true;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AppShell()),
        (_) => false,
      );
    } catch (_) {
      if (mounted)
        setState(() => error = 'Could not save setup. Please try again.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> otherAccount() async {
    final nav = Navigator.of(context);
    clearAllUserState(context);
    await prefs.clear();
    await AuthService.instance.signOut();
    if (nav.mounted)
      nav.pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AppShell()),
        (_) => false,
      );
  }

  @override
  Widget build(BuildContext context) {
    final steps = ['Capture', 'File index', 'Voice commands'];
    return CraftFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Image.asset(
                'assets/images/thoth-mark.png',
                width: 36,
                height: 36,
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Thothcraft',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
                ),
              ),
              if (widget.review)
                IconButton(
                  tooltip: 'Close',
                  onPressed: busy ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
          const SizedBox(height: 30),
          Row(
            children: List.generate(
              3,
              (i) => Expanded(
                child: Container(
                  height: 3,
                  margin: const EdgeInsets.only(right: 6),
                  color: i <= step ? _copper : Colors.white24,
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'DEVICE SETUP   /   ${step + 1} OF 3',
            style: const TextStyle(
              color: _copper,
              letterSpacing: 1.4,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            steps[step],
            style: const TextStyle(
              fontSize: 30,
              letterSpacing: -1,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 16),
          if (step == 0) ...[
            const Text(
              'Thoth uses your selected context to answer questions and carry out tasks. Recording starts only when you ask or enable it.',
            ),
            if (!prefs.aiConsentGiven) ...[
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: consent,
                onChanged: (v) => setState(() => consent = v == true),
                title: const Text('Allow AI processing'),
                subtitle: const Text(
                  'Process my messages, tasks and shared context on my Edge Brain and the services I connect.',
                ),
              ),
              Wrap(
                children: [
                  for (final kind in ['Privacy', 'Terms'])
                    TextButton(
                      onPressed: () => launchUrl(
                        Uri.https(
                          'www.thothcraft.com',
                          '/${kind.toLowerCase()}',
                        ),
                      ),
                      child: Text(kind),
                    ),
                  TextButton(
                    onPressed: otherAccount,
                    child: const Text('Change account'),
                  ),
                ],
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: save,
              onChanged: (v) => setState(() => save = v),
              title: const Text('Save speech to Timeline'),
              subtitle: const Text(
                'Keep text from mobile recordings transcribed by your Brain.',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: nearby,
              onChanged: (v) => setState(() => nearby = v),
              title: const Text('Find nearby devices'),
              subtitle: const Text(
                'Request Bluetooth access for your watch, necklace and Room1.',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: notify,
              onChanged: (v) => setState(() => notify = v),
              title: const Text('Request notifications'),
              subtitle: const Text('Allow task updates and dream reminders.'),
            ),
          ] else if (step == 1) ...[
            if (Platform.isAndroid)
              const PhoneIndex()
            else
              const Text('Browse shared folders from Devices.'),
            const SizedBox(height: 12),
            const Text('This step is optional. Continue to skip it.'),
          ] else ...[
            const Text(
              'Tap the waveform beside Ask Thoth to start a voice conversation. Closing the voice panel stops the microphone.',
            ),
            const SizedBox(height: 20),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.keyboard_outlined),
              title: Text('Ctrl + Shift + M'),
              subtitle: Text(
                'Open voice from Timeline or Tasks with a connected keyboard.',
              ),
            ),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.devices),
              title: Text('Devices'),
              subtitle: Text(
                'Review the Brain connection and set up wearables from the top left.',
              ),
            ),
            const Text(
              'Screen controls and recording permissions remain separate in Settings.',
            ),
          ],
          if (error != null)
            Text(error!, style: const TextStyle(color: _copper)),
          const SizedBox(height: 24),
          Row(
            children: [
              if (step > 0)
                TextButton(
                  onPressed: busy ? null : () => setState(() => step--),
                  child: const Text('Back'),
                ),
              const Spacer(),
              FilledButton.icon(
                onPressed: busy || !consent
                    ? null
                    : () => step < 2 ? setState(() => step++) : finish(),
                label: Text(
                  step < 2
                      ? 'Continue'
                      : busy
                      ? 'Saving…'
                      : widget.review
                      ? 'Save'
                      : 'Open Thothcraft',
                ),
                icon: const Icon(Icons.arrow_forward, size: 17),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
