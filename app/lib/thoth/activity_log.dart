/// Post digital/physical activity events to Brain ``/v1/activity`` so the
/// timeline shows what every device was doing. Best-effort, never throws.
library;

import 'dart:convert';

import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';

Future<void> logDeviceActivity(String device, String label, {String? detail, String kind = 'digital'}) async {
  try {
    await makeApiCall(
      url: '${Env.apiBaseUrl}v1/activity',
      headers: const {},
      method: 'POST',
      body: jsonEncode({
        'device': device,
        'kind': kind,
        'label': label,
        if (detail != null) 'detail': detail,
        'ts': DateTime.now().toUtc().toIso8601String(),
      }),
      signOutOn401: false,
    );
  } catch (_) {}
}

/// Post digital activity from this phone.
Future<void> logPhoneActivity(String label, {String? detail}) => logDeviceActivity('phone', label, detail: detail);
