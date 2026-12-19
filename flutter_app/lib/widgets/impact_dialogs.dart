import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';

/// Show the active impact factor table, formula, primary sources, static
/// copyable research prompt, and local JSON import/rollback controls.
Future<void> openImpactSourcesDialog(
  BuildContext context,
  AppState state,
) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final i18n = state.i18n;
        final scheme = Theme.of(context).colorScheme;
        final factors = state.impactFactors;
        final devActive = state.isDeveloperMode;

        if (!devActive) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (ctx.mounted && Navigator.of(ctx).canPop()) {
              Navigator.of(ctx).pop();
            }
          });
        }

        return AlertDialog(
          title: Row(
            children: [
              Expanded(child: Text(i18n.tr('impactDialogTitle'))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: state.impactFactorsCustom
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  state.impactFactorsCustom
                      ? i18n.tr('impactCustomBadge')
                      : i18n.tr('impactDefaultBadge'),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: state.impactFactorsCustom
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 520),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${factors.version} · ${factors.updatedAt}',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (state.impactFactorsProblem != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        state.impactFactorsProblem!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                  if (state.impactMessage != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      state.impactMessage!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: state.impactError ? scheme.error : scheme.primary,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    i18n.tr('impactFormulaTitle'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.tr('impactFormulaBody', [factors.cacheReadWeight]),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          factors.workloadBasis,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    i18n.tr('impactRangesTitle'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _FactorRow(
                    label: i18n.tr('impactEnergyLabel'),
                    value: '${factors.energyWhPer1k.formatCompact()} ${factors.energyUnit}',
                  ),
                  _FactorRow(
                    label: i18n.tr('impactDirectWaterLabel'),
                    value: '${factors.directWaterMlPer1k.formatCompact()} ${factors.waterUnit}',
                  ),
                  _FactorRow(
                    label: i18n.tr('impactIndirectWaterLabel'),
                    value: '${factors.indirectWaterMlPer1k.formatCompact()} ${factors.waterUnit}',
                  ),
                  const SizedBox(height: 12),
                  Text(
                    i18n.tr('impactSourcesTitle'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final src in factors.sources) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${src.name} (${src.publishedDate})',
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            src.scopeNote,
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 3),
                          SelectableText(
                            src.url,
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.end,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('impact-copy-prompt'),
                  onPressed: () {
                    Clipboard.setData(
                      const ClipboardData(text: staticImpactResearchPrompt),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(i18n.tr('impactPromptCopied')),
                        duration: const Duration(seconds: 3),
                      ),
                    );
                  },
                  icon: const Icon(Icons.copy, size: 16),
                  label: Text(i18n.tr('impactCopyPrompt')),
                ),
                FilledButton.tonalIcon(
                  key: const ValueKey('impact-open-import'),
                  onPressed: devActive
                      ? () => openImpactImportDialog(context, state)
                      : null,
                  icon: const Icon(Icons.upload_file, size: 16),
                  label: Text(i18n.tr('impactUpdateBtn')),
                ),
                if (state.impactFactorsCanRollback)
                  OutlinedButton(
                    key: const ValueKey('impact-rollback-btn'),
                    onPressed: !devActive
                        ? null
                        : () {
                            if (!state.isDeveloperMode) return;
                            final ok = state.rollbackImpactFactorTable();
                            if (ok && context.mounted && state.impactMessage != null) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(state.impactMessage!),
                                  duration: const Duration(seconds: 3),
                                ),
                              );
                            }
                          },
                    child: Text(i18n.tr('impactRollbackBtn')),
                  ),
                if (state.impactFactorsCustom)
                  TextButton(
                    key: const ValueKey('impact-reset-btn'),
                    onPressed: !devActive
                        ? null
                        : () {
                            if (!state.isDeveloperMode) return;
                            state.resetImpactFactorTable();
                          },
                    child: Text(i18n.tr('impactResetBtn')),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(i18n.tr('closeCard')),
                ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

class _FactorRow extends StatelessWidget {
  const _FactorRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Wrap(
        spacing: 12,
        runSpacing: 2,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          Text(
            value,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Dialog for importing a validated JSON factor table (pasted or loaded from a
/// saved JSON file), previewing its plain-text diff, and explicitly applying it.
Future<void> openImpactImportDialog(
  BuildContext context,
  AppState state,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _ImpactImportDialog(state: state),
  );
}

class _ImpactImportDialog extends StatefulWidget {
  const _ImpactImportDialog({required this.state});

  final AppState state;

  @override
  State<_ImpactImportDialog> createState() => _ImpactImportDialogState();
}

class _ImpactImportDialogState extends State<_ImpactImportDialog> {
  final TextEditingController _jsonCtrl = TextEditingController();
  final TextEditingController _fileCtrl = TextEditingController();
  ImpactFactorTable? _candidate;
  List<String>? _diff;
  String? _error;

  @override
  void dispose() {
    _jsonCtrl.dispose();
    _fileCtrl.dispose();
    super.dispose();
  }

  void _previewJson() {
    try {
      final res = widget.state.previewImpactFactorJson(_jsonCtrl.text);
      setState(() {
        _candidate = res.table;
        _diff = res.diff;
        _error = null;
      });
    } on ImpactFactorError catch (e) {
      setState(() {
        _candidate = null;
        _diff = null;
        _error = e.message;
      });
    }
  }

  void _loadFile() {
    try {
      final res = widget.state.previewImpactFactorFile(_fileCtrl.text);
      _jsonCtrl.text = res.table.toPrettyJson();
      setState(() {
        _candidate = res.table;
        _diff = res.diff;
        _error = null;
      });
    } on ImpactFactorError catch (e) {
      setState(() {
        _candidate = null;
        _diff = null;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final devActive = widget.state.isDeveloperMode;
        if (!devActive) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && Navigator.of(context).canPop()) {
              Navigator.of(context).pop();
            }
          });
        }
        final i18n = widget.state.i18n;
        final scheme = Theme.of(context).colorScheme;

        return AlertDialog(
      title: Text(i18n.tr('impactImportTitle')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 500),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                i18n.tr('impactImportHint'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('impact-file-input'),
                      controller: _fileCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        border: const OutlineInputBorder(),
                        labelText: i18n.tr('impactFilePathLabel'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('impact-load-file-btn'),
                    onPressed: _loadFile,
                    child: Text(i18n.tr('impactLoadFileBtn')),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('impact-json-input'),
                controller: _jsonCtrl,
                maxLines: 8,
                onChanged: (_) {
                  if (_candidate != null || _diff != null) {
                    setState(() {
                      _candidate = null;
                      _diff = null;
                    });
                  }
                },
                decoration: InputDecoration(
                  alignLabelWithHint: true,
                  border: const OutlineInputBorder(),
                  labelText: i18n.tr('impactJsonLabel'),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Container(
                  key: const ValueKey('impact-import-error'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _error!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
              if (_diff != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const ValueKey('impact-diff-preview'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('impactDiffTitle'),
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (_diff!.isEmpty)
                        Text(
                          i18n.tr('impactDiffNone'),
                          style: Theme.of(context).textTheme.bodySmall,
                        )
                      else
                        for (final line in _diff!)
                          Text(
                            line,
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(i18n.tr('closeCard')),
        ),
        OutlinedButton(
          key: const ValueKey('impact-preview-btn'),
          onPressed: _previewJson,
          child: Text(i18n.tr('impactPreviewBtn')),
        ),
        FilledButton(
          key: const ValueKey('impact-apply-btn'),
          onPressed: !devActive || _candidate == null || (_diff?.isEmpty ?? true)
              ? null
              : () {
                  if (!widget.state.isDeveloperMode) return;
                  final ok = widget.state.applyImpactFactorTable(_candidate!);
                  if (ok && context.mounted) {
                    Navigator.of(context).pop();
                    if (widget.state.impactMessage != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(widget.state.impactMessage!),
                          duration: const Duration(seconds: 3),
                        ),
                      );
                    }
                  } else if (context.mounted && widget.state.impactMessage != null) {
                    setState(() => _error = widget.state.impactMessage);
                  }
                },
          child: Text(i18n.tr('impactApplyBtn')),
        ),
      ],
    );
      },
    );
  }
}
