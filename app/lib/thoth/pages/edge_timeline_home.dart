import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import 'package:omi/backend/http/api/messages.dart';
import 'package:omi/backend/http/shared.dart';
import 'package:omi/env/env.dart';
import 'package:omi/pages/chat/chat_route.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/thoth/reality_check.dart';
import 'package:omi/thoth/room_provider.dart';
import 'package:omi/thoth/watch_activity_relay.dart';
import 'package:omi/thoth/widgets/day_timeline.dart';
import 'package:omi/thoth/widgets/thoth_presence.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/widgets/home_bottom_bar.dart';

import 'desk_map.dart';

class EdgeTimelineHome extends StatefulWidget {
  const EdgeTimelineHome({
    super.key,
    required this.onUnsupported,
    required this.openConversations,
    this.loadTimeline = _fetchTimeline,
    this.showRoom = true,
  });

  final VoidCallback onUnsupported;
  final VoidCallback openConversations;
  final TimelineLoader loadTimeline;

  /// Room presence + room map header (needs a [RoomProvider]).
  final bool showRoom;

  @override
  State<EdgeTimelineHome> createState() => _EdgeTimelineHomeState();
}

Uri _timelineUri(String path) {
  final baseUrl = Env.apiBaseUrl;
  if (baseUrl == null) throw const FormatException();
  return Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/').resolve(path);
}

Future<http.Response?> _fetchTimeline(DateTime end, int minutes) => makeApiCall(
      url: _timelineUri('v1/local/timeline')
          .replace(queryParameters: {'minutes': '$minutes', 'end': end.toUtc().toIso8601String()})
          .toString(),
      headers: const {},
      method: 'GET',
      body: '',
      signOutOn401: false,
    );

Future<void> _savePin(DateTime at, String text) async {
  final response = await makeApiCall(
    url: _timelineUri('v1/local/timeline/observations').toString(),
    headers: const {'Content-Type': 'application/json'},
    method: 'POST',
    body: jsonEncode({
      'observations': [
        {
          'id': 'pin-${DateTime.now().microsecondsSinceEpoch}',
          'ts': at.toUtc().toIso8601String(),
          'kind': 'note.pin',
          'device': 'Phone notes',
          'label': text,
          'source_id': '${at.millisecondsSinceEpoch}',
        }
      ],
    }),
    signOutOn401: false,
  );
  if (response == null || response.statusCode ~/ 100 != 2) throw StateError('pin rejected');
}

class _EdgeTimelineHomeState extends State<EdgeTimelineHome> {
  bool _initial = true;
  bool _offline = false;

  @override
  void initState() {
    super.initState();
    if (widget.showRoom) {
      WatchActivityRelay.instance.start();
      RealityCheckService.instance.start();
    }
  }

  /// Wraps the loader: a 404 on the very first request means this backend has
  /// no timeline endpoint (fall back to the classic Home); other failures only
  /// flag the header as offline.
  Future<http.Response?> _load(DateTime end, int minutes) async {
    http.Response? response;
    try {
      response = await widget.loadTimeline(end, minutes);
    } catch (_) {
      if (mounted) setState(() => _offline = true);
      rethrow;
    }
    if (!mounted) return response;
    if (response?.statusCode == 404 && _initial) {
      widget.onUnsupported();
      return response;
    }
    final ok = response?.statusCode == 200;
    setState(() {
      _offline = !ok;
      if (ok) _initial = false;
    });
    return response;
  }

  void _chat(DateTime start, DateTime end) {
    if (_offline) return;
    final time = MaterialLocalizations.of(context);
    String clock(DateTime t) => time.formatTimeOfDay(TimeOfDay.fromDateTime(t),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    openChatSheet(
      context,
      ChatPage(
        isPivotBottom: false,
        initialChatContext: ChatPageContext(
          type: 'timeline',
          startDate: start.toUtc().toIso8601String(),
          endDate: end.toUtc().toIso8601String(),
          title: '${time.formatShortDate(start)} ${clock(start)}–${clock(end)}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListView(
      key: const Key('edge_timeline_home'),
      padding: EdgeInsets.fromLTRB(16, 4, 16, homeChatBarClearance(context)),
      children: [
        if (widget.showRoom) ...[
          const ThothPresence(),
          DeskMap(context.read<RoomProvider>()),
        ],
        Row(
          children: [
            Expanded(child: Text(l10n.activity, style: Theme.of(context).textTheme.headlineSmall)),
            Text(_offline
                ? l10n.offline
                : _initial
                    ? l10n.loading
                    : l10n.connected),
            IconButton(
              key: const Key('edge_timeline_conversations'),
              tooltip: l10n.conversations,
              onPressed: widget.openConversations,
              icon: const Icon(Icons.forum_outlined),
            ),
          ],
        ),
        DayTimeline(load: _load, onPin: _savePin, onChat: _chat),
      ],
    );
  }
}
