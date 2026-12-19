import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';

/// Open the shared Quick Note dialog (available from Today and the app header / `n`).
Future<void> openQuickNoteDialog(BuildContext context, AppState state) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _QuickNoteDialog(state: state),
  );
  if (saved == true && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(state.i18n.tr('quickLogSaved')),
        duration: const Duration(seconds: 2),
      ),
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
  DateTime? _endedAt;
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

  static String _formatLocalDateTime(DateTime dt) {
    final l = dt.toLocal();
    String p2(int n) => n < 10 ? '0$n' : '$n';
    return '${l.year}-${p2(l.month)}-${p2(l.day)} ${p2(l.hour)}:${p2(l.minute)}';
  }

  Future<void> _pickEndTime() async {
    final now = DateTime.now();
    final retention = widget.state.retentionDays;
    final firstDate = retention != null
        ? now.subtract(Duration(days: retention))
        : now.subtract(const Duration(days: 3650));
    final initial = (_endedAt ?? now).toLocal();
    final clampedInitial = initial.isBefore(firstDate)
        ? firstDate
        : (initial.isAfter(now) ? now : initial);

    final pickedDate = await showDatePicker(
      context: context,
      initialDate: clampedInitial,
      firstDate: firstDate,
      lastDate: now,
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(clampedInitial),
    );
    if (pickedTime == null || !mounted) return;
    setState(() {
      _endedAt = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime.hour,
        pickedTime.minute,
      );
      _error = null;
    });
  }

  void _save() {
    final mins = int.tryParse(_minutes.text.trim());
    if (mins == null || mins < 0 || mins > maxDurationMinutes) {
      setState(() => _error = widget.state.i18n.tr('quickLogInvalidMins'));
      return;
    }
    final err = widget.state.logQuickNote(
      title: _title.text,
      summary: _summary.text,
      topic: _topic.text,
      agent: _agent.text,
      durationMinutes: mins,
      endedAt: _endedAt,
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
              if (widget.state.recentUnmutedTopics.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final topic in widget.state.recentUnmutedTopics)
                      ActionChip(
                        key: ValueKey('quick-note-topic-chip-$topic'),
                        label: Text(topic),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _topic.text = topic),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _endedAt == null
                          ? i18n.tr('quickLogEndedNow')
                          : i18n.tr('quickLogEndedAt', [_formatLocalDateTime(_endedAt!)]),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (_endedAt != null)
                    TextButton(
                      key: const ValueKey('quick-note-reset-time'),
                      onPressed: () => setState(() => _endedAt = null),
                      child: Text(i18n.tr('quickLogUseNow')),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('quick-note-pick-time'),
                    onPressed: _pickEndTime,
                    icon: const Icon(Icons.schedule, size: 15),
                    label: Text(i18n.tr('quickLogPickTime')),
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
