import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';

/// Material symbol for a shared topic-group icon name (task 07 §5).
IconData groupIconData(String name) => switch (name) {
  'code' => Icons.code,
  'mail' => Icons.mail_outline,
  'image' => Icons.image_outlined,
  'computer' => Icons.computer,
  'edit' => Icons.edit_outlined,
  'school' => Icons.school_outlined,
  'home' => Icons.home_outlined,
  'event' => Icons.event_outlined,
  'help' => Icons.help_outline,
  'chart' => Icons.bar_chart,
  'music' => Icons.music_note_outlined,
  'game' => Icons.sports_esports_outlined,
  'work' => Icons.work_outline,
  'star' => Icons.star_outline,
  'build' => Icons.build_outlined,
  _ => Icons.folder_outlined,
};

/// Small colour dot of a group.
class GroupDot extends StatelessWidget {
  const GroupDot({super.key, required this.color, this.size = 10});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// Dot + symbol + name of a group, used in pickers and lists.
class GroupLabel extends StatelessWidget {
  const GroupLabel({super.key, required this.state, required this.id, this.style});

  final AppState state;
  final String id;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final color = Color(state.groupColorValue(id));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GroupDot(color: color),
        const SizedBox(width: 6),
        Icon(groupIconData(state.groupIconName(id)), size: 14, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            state.groupName(id),
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      ],
    );
  }
}

/// Dropdown items for every group (and Uncategorised when [withUncategorised]).
List<DropdownMenuItem<String?>> groupMenuItems(
  AppState state, {
  bool withUncategorised = true,
}) => [
  for (final id in withUncategorised ? state.groupIdsWithUncategorised : state.topicGroups.ids)
    DropdownMenuItem<String?>(
      value: id,
      child: GroupLabel(state: state, id: id),
    ),
];

/// The group of an item map that carries a computed `group` id.
String groupIdOf(Map<String, Object?> item) =>
    (item['group'] ?? uncategorisedGroupId).toString();
