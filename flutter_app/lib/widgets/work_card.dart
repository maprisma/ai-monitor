import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../i18n.dart';
import '../services/sensitive_clipboard.dart';

/// Plain-text expandable card for a finished or live work entry.
///
/// All text from SQLite is rendered strictly via plain [Text] widgets (no HTML
/// or Markdown parsing) so markup-like titles/topics (`"<>"`, `"Q&A"`) always
/// render literally and are never empty (Known Low #6).
class WorkCard extends StatefulWidget {
  const WorkCard({
    super.key,
    required this.work,
    required this.i18n,
    this.liveSecondsOverride,
    this.initiallyExpanded = false,
    this.developerMode = false,
    this.onOpenUrl,
    this.groupColor,
    this.groupName,
    this.groupChoices = const [],
    this.onPutIntoGroup,
    this.onEdit,
    this.onDelete,
  });

  final Map<String, Object?> work;
  final AiMonitorI18n i18n;
  final int? liveSecondsOverride;
  final bool initiallyExpanded;
  final bool developerMode;
  final Future<void> Function(String url)? onOpenUrl;

  /// Colour and name of the work's topic group (task 07); the topic chip shows them.
  final Color? groupColor;
  final String? groupName;

  /// Groups offered by the topic chip's "Put into group…" menu (id, label).
  final List<(String, Widget)> groupChoices;

  /// Called with the chosen group id; pins the topic (always, also past tasks).
  final ValueChanged<String>? onPutIntoGroup;

  /// Optional GUI actions for finished entries (not exposed over MCP).
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  State<WorkCard> createState() => _WorkCardState();
}

class _WorkCardState extends State<WorkCard> {
  late bool _expanded = widget.initiallyExpanded;

  Future<void> _openGithubUrl(BuildContext context, String url) async {
    final safeUrl = cleanRepoUrl(url);
    if (safeUrl == null) return;
    try {
      final opener = widget.onOpenUrl;
      if (opener != null) {
        await opener(safeUrl);
        return;
      }
      final result = Platform.isWindows
          ? await Process.run('rundll32.exe', ['url.dll,FileProtocolHandler', safeUrl])
          : await Process.run('xdg-open', [safeUrl]);
      if (result.exitCode != 0 && context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text('${widget.i18n.tr('gitOpenGithub')}: could not open link.'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text('${widget.i18n.tr('gitOpenGithub')}: could not open link.'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  String? _outcomeBadge() {
    final status = widget.work['status']?.toString();
    if (status == 'paused') return widget.i18n.tr('paused');
    final outcome = widget.work['outcome']?.toString();
    return switch (outcome) {
      'auto_closed' => widget.i18n.tr('autoClosed'),
      'partial' => widget.i18n.tr('partial'),
      'cancelled' => widget.i18n.tr('cancelled'),
      _ => null,
    };
  }

  String? _formatLocalTimeRange(Object? startRaw, Object? endRaw) {
    DateTime? parse(Object? raw) {
      if (raw is! String || raw.trim().isEmpty) return null;
      return DateTime.tryParse(raw.trim())?.toLocal();
    }

    final start = parse(startRaw);
    final end = parse(endRaw);
    if (start == null && end == null) return null;
    String p2(int n) => n < 10 ? '0$n' : '$n';
    String hhmm(DateTime d) => '${p2(d.hour)}:${p2(d.minute)}';
    String day(DateTime d) => '${d.year}-${p2(d.month)}-${p2(d.day)}';
    if (start != null && end != null) {
      if (day(start) == day(end)) return '${hhmm(start)}–${hhmm(end)}';
      return '${day(start)} ${hhmm(start)} – ${day(end)} ${hhmm(end)}';
    }
    return start != null ? hhmm(start) : hhmm(end!);
  }

  String _formatCompactCount(int n) {
    if (n < 1000) return '$n';
    if (n < 1000000) {
      final k = n / 1000.0;
      return '${k.toStringAsFixed(n >= 10000 ? 0 : 1)}k';
    }
    return '${(n / 1000000.0).toStringAsFixed(1)}M';
  }

  String? _formatUsageMeta() {
    if (!widget.developerMode) return null;
    final inTok = (widget.work['input_tokens'] as num?)?.toInt();
    final outTok = (widget.work['output_tokens'] as num?)?.toInt();
    final cacheRead = (widget.work['cache_read_tokens'] as num?)?.toInt();
    final cacheWrite = (widget.work['cache_write_tokens'] as num?)?.toInt();
    final reasoning = (widget.work['reasoning_tokens'] as num?)?.toInt();
    final cost = (widget.work['cost_usd'] as num?)?.toDouble();
    final parts = <String>[];
    if (inTok != null || outTok != null) {
      final inStr = inTok == null ? '—' : _formatCompactCount(inTok);
      final outStr = outTok == null ? '—' : _formatCompactCount(outTok);
      parts.add('$inStr in / $outStr out');
    }
    if (cacheRead != null && cacheRead > 0) {
      parts.add(
        widget.i18n.tr('tokensCacheReadShort', [_formatCompactCount(cacheRead)]),
      );
    }
    if (cacheWrite != null && cacheWrite > 0) {
      parts.add(
        widget.i18n.tr('tokensCacheWriteShort', [_formatCompactCount(cacheWrite)]),
      );
    }
    if (reasoning != null && reasoning > 0) {
      parts.add(
        widget.i18n.tr('tokensReasoningShort', [_formatCompactCount(reasoning)]),
      );
    }
    if (cost != null && cost.isFinite) {
      parts.add('\$${cost.toStringAsFixed(cost < 0.01 && cost > 0 ? 4 : 2)}');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final title = (widget.work['title'] ?? '').toString();
    final rawTopic = (widget.work['topic'] ?? defaultTopic).toString();
    final topic = rawTopic.isEmpty ? defaultTopic : rawTopic;
    final agent = widget.work['agent']?.toString();
    final summary = widget.work['summary']?.toString();
    final highlights = (widget.work['highlights'] as List? ?? const [])
        .map((h) => h.toString())
        .where((h) => h.isNotEmpty)
        .toList();
    final seconds = widget.liveSecondsOverride ??
        ((widget.work['active_seconds'] as num?)?.toInt() ?? 0);
    final isLive = widget.work['status'] == 'active' || widget.work['status'] == 'paused';
    final timeLabel = isLive ? formatClock(seconds) : widget.i18n.formatDuration(seconds);
    final agentColor = Color(agentColorValue(agent));
    final badge = _outcomeBadge();
    final timeRange = !isLive
        ? _formatLocalTimeRange(widget.work['started_at'], widget.work['ended_at'])
        : null;
    final usageMeta = !isLive ? _formatUsageMeta() : null;
    final hasDetails =
        (summary != null && summary.isNotEmpty) ||
        highlights.isNotEmpty ||
        timeRange != null ||
        usageMeta != null;
    final repoName = (widget.work['repo_name'] ?? '').toString().trim();
    final repoBranch = (widget.work['repo_branch'] ?? '').toString().trim();
    final commitRange = formatCommitRange(
      widget.work['git_base_sha'],
      widget.work['git_head_sha'],
    );
    final githubUrl = cleanRepoUrl(widget.work['github_url']);
    final showDevContext =
        widget.developerMode &&
        (repoName.isNotEmpty ||
            repoBranch.isNotEmpty ||
            commitRange != null ||
            githubUrl != null);

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: hasDetails ? () => setState(() => _expanded = !_expanded) : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    margin: const EdgeInsets.only(top: 5, right: 8),
                    decoration: BoxDecoration(
                      color: agentColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    timeLabel,
                    style: textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (!isLive && (widget.onEdit != null || widget.onDelete != null))
                    PopupMenuButton<String>(
                      key: ValueKey('work-menu-${widget.work['id']}'),
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      icon: Icon(
                        Icons.more_vert,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                      onSelected: (action) {
                        if (action == 'edit') widget.onEdit?.call();
                        if (action == 'delete') widget.onDelete?.call();
                      },
                      itemBuilder: (context) => [
                        if (widget.onEdit != null)
                          PopupMenuItem<String>(
                            key: ValueKey('work-edit-${widget.work['id']}'),
                            value: 'edit',
                            child: Text(widget.i18n.tr('workEdit')),
                          ),
                        if (widget.onDelete != null)
                          PopupMenuItem<String>(
                            key: ValueKey('work-delete-${widget.work['id']}'),
                            value: 'delete',
                            child: Text(
                              widget.i18n.tr('workDelete'),
                              style: TextStyle(color: scheme.error),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _topicChip(context, topic, scheme),
                  if (agent != null && agent.isNotEmpty)
                    _ChipTag(
                      label: agent,
                      color: agentColor.withValues(alpha: 0.16),
                      textColor: scheme.onSurface,
                    ),
                  if (badge != null)
                    _ChipTag(
                      label: badge,
                      color: scheme.secondaryContainer,
                    ),
                  if (showDevContext && (repoName.isNotEmpty || repoBranch.isNotEmpty))
                    _ChipTag(
                      key: ValueKey('dev-repo-${widget.work['id']}'),
                      label: repoName.isNotEmpty && repoBranch.isNotEmpty
                          ? '$repoName · $repoBranch'
                          : (repoName.isNotEmpty ? repoName : repoBranch),
                      color: scheme.tertiaryContainer.withValues(alpha: 0.7),
                      textColor: scheme.onTertiaryContainer,
                    ),
                  if (showDevContext && commitRange != null)
                    _ChipTag(
                      key: ValueKey('dev-commits-${widget.work['id']}'),
                      label: commitRange,
                      color: scheme.surfaceContainerHighest,
                    ),
                  if (showDevContext && githubUrl != null)
                    Tooltip(
                      message: '${widget.i18n.tr('gitOpenGithub')}: $githubUrl',
                      child: InkWell(
                        key: ValueKey('dev-github-${widget.work['id']}'),
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => unawaited(_openGithubUrl(context, githubUrl)),
                        child: _ChipTag(
                          label: widget.i18n.tr('gitOpenGithub'),
                          color: scheme.primaryContainer.withValues(alpha: 0.75),
                          textColor: scheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                ],
              ),
              if (summary != null && summary.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  summary,
                  maxLines: _expanded ? null : 2,
                  overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              if (_expanded && (timeRange != null || usageMeta != null)) ...[
                const SizedBox(height: 6),
                Text(
                  [
                    ?timeRange,
                    ?usageMeta,
                  ].join(' · '),
                  key: ValueKey('work-expanded-meta-${widget.work['id']}'),
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (_expanded && highlights.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  widget.i18n.tr('highlights'),
                  style: textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                for (final bullet in highlights)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('• ', style: textTheme.bodySmall),
                        Expanded(child: Text(bullet, style: textTheme.bodySmall)),
                      ],
                    ),
                  ),
              ],
              if (!isLive) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: Tooltip(
                    message: widget.i18n.tr('copyForAiTip'),
                    child: TextButton.icon(
                      key: ValueKey('copy-for-ai-${widget.work['id']}'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () async {
                        final text = formatWorkForAiHandoff(
                          widget.work,
                          developerMode: widget.developerMode,
                          formatDuration: widget.i18n.formatDuration,
                        );
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        final ok = await copySensitiveText(text);
                        if (!mounted) return;
                        messenger?.showSnackBar(
                          SnackBar(
                            content: Text(
                              widget.i18n.tr(ok ? 'copiedForAi' : 'copyFailed'),
                            ),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      },
                      icon: const Icon(Icons.auto_awesome_outlined, size: 14),
                      label: Text(
                        widget.i18n.tr('copyForAi'),
                        style: textTheme.labelSmall,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    widget.i18n.tr('copyForAiClipboardNote'),
                    style: textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

extension on _WorkCardState {
  Widget _topicChip(BuildContext context, String topic, ColorScheme scheme) {
    final dot = widget.groupColor;
    final chip = _ChipTag(
      label: topic,
      color: dot != null
          ? dot.withValues(alpha: 0.18)
          : scheme.surfaceContainerHighest,
      leadingColor: dot,
      textColor: dot != null ? scheme.onSurface : null,
    );
    final onPick = widget.onPutIntoGroup;
    if (onPick == null || widget.groupChoices.isEmpty) {
      return widget.groupName == null
          ? chip
          : Tooltip(message: widget.groupName!, child: chip);
    }
    final i18n = widget.i18n;
    return PopupMenuButton<String>(
      key: ValueKey('topic-chip-${widget.work['id']}'),
      tooltip: '${widget.groupName ?? ''} · ${i18n.tr('putIntoGroup')}',
      onSelected: onPick,
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          enabled: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr('putIntoGroup'),
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 2),
              SizedBox(
                width: 240,
                child: Text(
                  i18n.tr('putIntoGroupHint'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
        const PopupMenuDivider(),
        for (final (id, label) in widget.groupChoices)
          PopupMenuItem<String>(
            key: ValueKey('put-into-$id'),
            value: id,
            child: label,
          ),
      ],
      child: chip,
    );
  }
}

class _ChipTag extends StatelessWidget {
  const _ChipTag({
    super.key,
    required this.label,
    required this.color,
    this.textColor,
    this.leadingColor,
  });

  final String label;
  final Color color;
  final Color? textColor;
  final Color? leadingColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leadingColor != null) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: leadingColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: textColor ?? Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
