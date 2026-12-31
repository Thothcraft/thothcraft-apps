import 'package:flutter/material.dart';

import 'package:omi/pages/conversations/conversations_page.dart';
import 'package:omi/pages/home/widgets/home_daily_recaps.dart';
import 'package:omi/pages/phone_calls/active_call_banner.dart';
import 'package:omi/thoth/pages/companion_page.dart';
import 'package:omi/thoth/pages/edge_timeline_home.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Home shows the canonical lane timeline on Edge and preserves the
/// conversations list, including live capture and Daily Recaps. The Thoth
/// workspace (chat, tasks, devices) opens from the timeline header — the
/// shell does not duplicate the workspace's own tasks surface.
class HomeContentPage extends StatefulWidget {
  const HomeContentPage({super.key, this.requestInitialLoad = true, this.loadRecaps, this.edgeTimeline = false});

  /// See [ConversationsPage.requestInitialLoad].
  final bool requestInitialLoad;

  /// Injectable for tests and the visual audit; defaults to the recaps endpoint.
  final RecentRecapsLoader? loadRecaps;
  final bool edgeTimeline;

  @override
  State<HomeContentPage> createState() => HomeContentPageState();
}

class HomeContentPageState extends State<HomeContentPage> {
  final GlobalKey<State<ConversationsPage>> _listKey = GlobalKey<State<ConversationsPage>>();

  bool _showConversations = false;
  bool _openedConversations = false;
  bool _timelineUnsupported = false;

  void scrollToTop() {
    final list = _listKey.currentState;
    if (list != null) (list as dynamic).scrollToTop();
  }

  void _openConversations() => setState(() {
        _openedConversations = true;
        _showConversations = true;
      });

  void _openWorkspace() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back),
                    label: Text(context.l10n.goBack),
                  ),
                ),
                const Expanded(child: CompanionPage()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.edgeTimeline) return _conversations();
    final hasTimeline = !_timelineUnsupported;
    return IndexedStack(
      index: _showConversations ? 1 : 0,
      children: [
        TickerMode(
          enabled: !_showConversations,
          child: Column(
            children: [
              const ActiveCallTopBar(),
              Expanded(
                child: hasTimeline
                    // The lane timeline is the Home surface; the workspace opens
                    // from its header.
                    ? EdgeTimelineHome(
                        onUnsupported: () => setState(() => _timelineUnsupported = true),
                        openWorkspace: _openWorkspace,
                        openConversations: _openConversations,
                      )
                    // Older brains without the lanes endpoint keep the workspace
                    // as Home, with the timeline behind the workspace's own
                    // advanced view.
                    : CompanionPage(
                        details: EdgeTimelineHome(
                          onUnsupported: () {},
                          openConversations: _openConversations,
                        ),
                      ),
              ),
            ],
          ),
        ),
        if (_openedConversations)
          Column(
            children: [
              TextButton.icon(
                onPressed: () => setState(() => _showConversations = false),
                icon: const Icon(Icons.timeline),
                label: Text(context.l10n.activity),
              ),
              Expanded(child: _conversations()),
            ],
          )
        else
          const SizedBox.shrink(),
      ],
    );
  }

  Widget _conversations() {
    return ConversationsPage(
      key: _listKey,
      requestInitialLoad: widget.requestInitialLoad,
      loadRecaps: widget.loadRecaps,
    );
  }
}
