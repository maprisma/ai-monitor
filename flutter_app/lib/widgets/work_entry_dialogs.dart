import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';

/// Open the Edit dialog for a single finished work entry (title and summary).
Future<void> openEditWorkDialog(
  BuildContext context,
  AppState state,
  Map<String, Object?> work,
) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _EditWorkDialog(state: state, work: work),
  );
  if (saved == true && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(state.i18n.tr('workEditSaved')),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}

/// Open a confirmation dialog to permanently delete one finished work entry.
Future<void> openDeleteWorkDialog(
  BuildContext context,
  AppState state,
  Map<String, Object?> work,
) async {
  final i18n = state.i18n;
  final title = (work['title'] ?? '').toString();
  final workId = (work['id'] ?? '').toString();
  final expectedUpdatedAt = work['updated_at']?.toString();
  final expectedRevision = (work['revision'] as num?)?.toInt();

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        key: const ValueKey('work-delete-dialog'),
        title: Text(i18n.tr('workDeleteTitle')),
        content: Text(i18n.tr('workDeleteBody', [title])),
        actions: [
          TextButton(
            key: const ValueKey('work-delete-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(i18n.tr('cancel')),
          ),
          FilledButton(
            key: const ValueKey('work-delete-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(i18n.tr('workDeleteConfirm')),
          ),
        ],
      );
    },
  );
  if (confirmed != true || workId.isEmpty) return;
  final err = state.deleteFinishedWork(
    workId,
    expectedUpdatedAt: expectedUpdatedAt,
    expectedRevision: expectedRevision,
  );
  if (!context.mounted) return;
  final walTruncated = state.lastDeleteWalTruncated;
  final msg = err ??
      (walTruncated
          ? i18n.tr('workDeleted')
          : i18n.tr('workDeletedWalPending'));
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(
      content: Text(msg),
      duration: Duration(seconds: (err == null && walTruncated) ? 2 : 4),
    ),
  );
}

class _EditWorkDialog extends StatefulWidget {
  const _EditWorkDialog({required this.state, required this.work});

  final AppState state;
  final Map<String, Object?> work;

  @override
  State<_EditWorkDialog> createState() => _EditWorkDialogState();
}

class _EditWorkDialogState extends State<_EditWorkDialog> {
  late final TextEditingController _title = TextEditingController(
    text: (widget.work['title'] ?? '').toString(),
  );
  late final TextEditingController _summary = TextEditingController(
    text: (widget.work['summary'] ?? '').toString(),
  );
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _summary.dispose();
    super.dispose();
  }

  void _save() {
    final workId = (widget.work['id'] ?? '').toString();
    final err = widget.state.editFinishedWork(
      workId,
      title: _title.text,
      summary: _summary.text,
      expectedUpdatedAt: widget.work['updated_at']?.toString(),
      expectedRevision: (widget.work['revision'] as num?)?.toInt(),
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
      key: const ValueKey('work-edit-dialog'),
      title: Text(i18n.tr('workEditTitle')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('work-edit-title'),
                controller: _title,
                autofocus: true,
                maxLength: fieldCaps['title'],
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  labelText: i18n.tr('workEditTitleLabel'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('work-edit-summary'),
                controller: _summary,
                maxLines: 4,
                minLines: 2,
                maxLength: fieldCaps['summary'],
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  labelText: i18n.tr('workEditSummaryLabel'),
                  border: const OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  key: const ValueKey('work-edit-error'),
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
          key: const ValueKey('work-edit-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(i18n.tr('cancel')),
        ),
        FilledButton(
          key: const ValueKey('work-edit-save'),
          onPressed: _save,
          child: Text(i18n.tr('save')),
        ),
      ],
    );
  }
}
