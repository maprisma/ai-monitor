import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../widgets/group_visuals.dart';
import '../widgets/topic_group_card.dart';
import '../widgets/work_card.dart';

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
            onPressed: () => _openQuickNoteDialog(context),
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

  Future<void> _openQuickNoteDialog(BuildContext context) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _QuickNoteDialog(state: widget.state),
    );
    if (saved == true && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(widget.state.i18n.tr('quickLogSaved')),
          duration: const Duration(seconds: 2),
        ),
      );
    }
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

class _QuickNoteDialog extends StatefulWidget {
  const _QuickNoteDialog({required this.state});

  final AppState state;

  @override
  State<_QuickNoteDialog> createState() => _QuickNoteDialogState();
}

class _QuickNoteDialogState extends State<_QuickNoteDialog> {
  final _title = TextEditingController();
  final _summary = TextEditingController();
  final _topic = TextEditingController();
  final _agent = TextEditingController(text: 'ChatGPT Web');
  final _minutes = TextEditingController(text: '5');
  final _repo = TextEditingController();
  final _githubUrl = TextEditingController();
  String? _error;

  static const List<String> _webAssistantPresets = <String>[
    'ChatGPT Web',
    'Claude Web',
    'Gemini Web',
  ];

  @override
  void dispose() {
    _title.dispose();
    _summary.dispose();
    _topic.dispose();
    _agent.dispose();
    _minutes.dispose();
    _repo.dispose();
    _githubUrl.dispose();
    super.dispose();
  }

  void _save() {
    final mins = int.tryParse(_minutes.text.trim()) ?? 5;
    final err = widget.state.logQuickNote(
      title: _title.text,
      summary: _summary.text,
      topic: _topic.text,
      agent: _agent.text,
      durationMinutes: mins.clamp(0, maxDurationMinutes),
      repoName: widget.state.isDeveloperMode ? _repo.text : null,
      githubUrl: widget.state.isDeveloperMode ? _githubUrl.text : null,
    );
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.state.i18n;
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('quick-note-dialog'),
      title: Text(i18n.tr('quickLogTitle')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                i18n.tr('quickLogHint'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('quick-note-title'),
                controller: _title,
                autofocus: true,
                maxLength: fieldCaps['title'],
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  hintText: i18n.tr('quickLogTitlePh'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('quick-note-summary'),
                controller: _summary,
                maxLines: 3,
                minLines: 2,
                maxLength: fieldCaps['summary'],
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  hintText: i18n.tr('quickLogSummaryPh'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      key: const ValueKey('quick-note-topic'),
                      controller: _topic,
                      maxLength: fieldCaps['topic'],
                      decoration: InputDecoration(
                        isDense: true,
                        counterText: '',
                        hintText: i18n.tr('quickLogTopicPh'),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('quick-note-minutes'),
                      controller: _minutes,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: i18n.tr('quickLogMins'),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('quick-note-agent'),
                controller: _agent,
                maxLength: fieldCaps['agent'],
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  hintText: i18n.tr('quickLogAgentPh'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final preset in _webAssistantPresets)
                    ActionChip(
                      label: Text(preset),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() => _agent.text = preset),
                    ),
                ],
              ),
              if (widget.state.isDeveloperMode) ...[
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('quick-note-repo'),
                  controller: _repo,
                  maxLength: fieldCaps['repo_name'],
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    labelText: i18n.tr('gitRepo'),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('quick-note-github-url'),
                  controller: _githubUrl,
                  maxLength: fieldCaps['github_url'],
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    labelText: 'GitHub / GitLab / Codeberg URL',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  key: const ValueKey('quick-note-error'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('quick-note-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(i18n.tr('quickLogCancel')),
        ),
        FilledButton(
          key: const ValueKey('quick-note-save'),
          onPressed: _save,
          child: Text(i18n.tr('quickLogSave')),
        ),
      ],
    );
  }
}
