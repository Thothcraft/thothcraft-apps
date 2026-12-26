import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:provider/provider.dart';

import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/services/dev_controls/addressability_catalog.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/platform/platform_manager.dart';

/// Home and Tasks as two large words at the top of the shell; the selected one is in full ink, the
/// other muted. It replaces the bottom tab bar. [trailing] holds the selected page's own actions.
class HomeTabSwitcher extends StatelessWidget {
  const HomeTabSwitcher({super.key, required this.onTabTap, this.trailing});

  /// [isRepeat] is true when the tapped tab is already selected (scroll it to the top).
  final void Function(int index, bool isRepeat) onTabTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final selected = context.select<HomeProvider, int>((home) => home.selectedIndex);
    final l10n = context.l10n;
    final thoth = Env.profile == AppEnvironmentProfile.thoth;
    if(thoth){
      final dark=Theme.of(context).brightness==Brightness.dark;
      Widget choice(int index,String name,IconData icon,Key key){
        final active=index==selected;
        final fg=active?(dark?const Color(0xff211913):Colors.white):OmiColors.textSecondary;
        return Expanded(child:Semantics(selected:active,child:TextButton.icon(
          key:key,onPressed:(){primaryFocus?.unfocus();onTabTap(index,active);HapticFeedback.selectionClick();},
          style:TextButton.styleFrom(foregroundColor:fg,backgroundColor:active?(dark?const Color(0xffffb691):const Color(0xff984420)):Colors.transparent,
          shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(12)),minimumSize:const Size(0,44)),
          icon:Icon(icon,size:17),label:Text(name,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontWeight:FontWeight.w600)),
        )));
      }
      return Container(margin:const EdgeInsets.fromLTRB(16,6,16,14),padding:const EdgeInsets.all(4),
        decoration:BoxDecoration(color:dark?const Color(0xff24231f):const Color(0xfff3f0ea),borderRadius:BorderRadius.circular(16)),
        child:Row(children:[
        choice(HomeProvider.homeTab,l10n.timeline,Icons.timeline,OmiKeys.homeTabHome),
        choice(HomeProvider.tasksTab,l10n.tasks,Icons.task_alt,OmiKeys.homeTabTasks),
      ]));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(OmiSpacing.md, 0, OmiSpacing.sm, OmiSpacing.xxs),
      child: Row(
        children: [
          // Conversations live in Home now, so the catalogued Conversations control is the Home tab.
          KeyedSubtree(
            key: OmiKeys.homeTabConversations,
            child: _tab(context, selected, HomeProvider.homeTab, thoth ? l10n.timeline : l10n.home, 'Home',
                OmiKeys.homeTabHome),
          ),
          const SizedBox(width: OmiSpacing.sm),
          _tab(context, selected, HomeProvider.tasksTab, l10n.tasks, 'Tasks', OmiKeys.homeTabTasks),
          const SizedBox(width: OmiSpacing.sm),
          if (!thoth) _tab(context, selected, HomeProvider.roomTab, l10n.room, 'Room', OmiKeys.homeTabRoom),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }

  /// [analyticsName] is the stable event name; [label] is what the reader sees and hears.
  Widget _tab(BuildContext context, int selected, int index, String label, String analyticsName, Key key) {
    final isSelected = selected == index;
    void select() {
      onTabTap(index, isSelected);
      primaryFocus?.unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        HapticFeedback.selectionClick();
        PlatformManager.instance.analytics.bottomNavigationTabClicked(analyticsName);
      });
    }

    // excludeSemantics hides the detector's own tap action, so the node carries it explicitly.
    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      excludeSemantics: true,
      onTap: select,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: select,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kOmiMinTapTarget),
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              style: OmiType.title2.copyWith(
                  fontWeight: FontWeight.w700, color: isSelected ? OmiColors.textPrimary : OmiColors.textTertiary),
              child: Text(label),
            ),
          ),
        ),
      ),
    );
  }
}
