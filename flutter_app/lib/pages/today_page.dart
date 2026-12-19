import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../widgets/group_visuals.dart';
import '../widgets/quick_note_dialog.dart';
import '../widgets/topic_group_card.dart';
import '../widgets/work_card.dart';
import '../widgets/work_entry_dialogs.dart';

/// Today page: live running works with 1 s clock + today's finished cards grouped by topic.
class TodayPage extends StatefulWidget {
  const TodayPage({super.key, required this.state});

  final AppState state;

  @override
  State<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends State<TodayPage> {
  final Set<String> _open = <String>{};

  Widget _doneCard(Map<String, Object?> w) {
    final state = widget.state;
    final groupId = groupIdOf(w);
    final rawTopic = (w['topic'] ?? '').toString();
    final topic = rawTopic.isEmpty ? defaultTopic : rawTopic;
    return WorkCard(
      key: ValueKey('done-${w['id']}'),
      work: w,
      i18n: state.i18n,
      developerMode: state.isDeveloperMode,
      groupColor: Color(state.groupColorValue(groupId)),
      groupName: state.groupName(groupId),
      groupChoices: [
        for (final id in state.topicGroups.ids)
          (id, GroupLabel(state: state, id: id)),
      ],
      onPutIntoGroup: (id) => state.pinTopicToGroup(topic, id),
      onEdit: () => openEditWorkDialog(context, state, w),
      onDelete: () => openDeleteWorkDialog(context, state, w),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final i18n = state.i18n;
    final live = state.liveWorks;
    final done = state.doneToday;
    final clusters = groupWorksByTopicCluster(
      done,
      preserveOrder: true,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 680;

        final liveColumn = _SectionColumn(
          title: i18n.tr('runningNow'),
          emptyText: i18n.tr('noLiveWorks'),
          children: [
            for (final w in live)
              WorkCard(
                key: ValueKey('live-${w['id']}'),
                work: w,
                i18n: i18n,
                developerMode: state.isDeveloperMode,
                liveSecondsOverride: liveWorkSeconds(
                  w,
                  state.snapshotAtMs,
                  state.nowMs,
                ),
              ),
          ],
        );

        final doneColumn = _SectionColumn(
          title: i18n.tr('finishedToday'),
          emptyText: i18n.tr('noFinishedToday'),
          children: [
            for (final c in clusters)
              if (c.totalWorks == 1)
                _doneCard(c.works.first)
              else
                TopicGroupCard(
                  key: ValueKey('today-cluster-${c.id}'),
                  cluster: c,
                  expanded: _open.contains('today::${c.id}'),
                  onToggle: () => setState(() {
                    final k = 'today::${c.id}';
                    if (!_open.add(k)) _open.remove(k);
                  }),
                  groupColor: Color(state.groupColorValue(c.group)),
                  i18n: i18n,
                  itemBuilder: _doneCard,
                ),
          ],
        );

        final quickNoteBar = Align(
          alignment: Alignment.centerRight,
          child: FilledButton.tonalIcon(
            key: const ValueKey('today-quick-note-btn'),
            onPressed: () => openQuickNoteDialog(context, widget.state),
            icon: const Icon(Icons.note_add_outlined, size: 16),
            label: Text(i18n.tr('quickLogBtn')),
          ),
        );

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              quickNoteBar,
              const SizedBox(height: 12),
              if (wide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: liveColumn),
                    const SizedBox(width: 16),
                    Expanded(child: doneColumn),
                  ],
                )
              else ...[
                liveColumn,
                const SizedBox(height: 16),
                doneColumn,
              ],
            ],
          ),
        );
      },
    );
  }
}

class _SectionColumn extends StatelessWidget {
  const _SectionColumn({
    required this.title,
    required this.emptyText,
    required this.children,
  });

  final String title;
  final String emptyText;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (children.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                emptyText,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            children[i],
          ],
      ],
    );
  }
}
