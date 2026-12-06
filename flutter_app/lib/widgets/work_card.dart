import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../i18n.dart';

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
    this.groupColor,
    this.groupName,
    this.groupChoices = const [],
    this.onPutIntoGroup,
  });

  final Map<String, Object?> work;
  final AiMonitorI18n i18n;
  final int? liveSecondsOverride;
  final bool initiallyExpanded;

  /// Colour and name of the work's topic group (task 07); the topic chip shows them.
  final Color? groupColor;
  final String? groupName;

  /// Groups offered by the topic chip's "Put into group…" menu (id, label).
  final List<(String, Widget)> groupChoices;

  /// Called with the chosen group id; pins the topic (always, also past tasks).
  final ValueChanged<String>? onPutIntoGroup;

  @override
  State<WorkCard> createState() => _WorkCardState();
}

class _WorkCardState extends State<WorkCard> {
  late bool _expanded = widget.initiallyExpanded;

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
    final hasDetails = (summary != null && summary.isNotEmpty) || highlights.isNotEmpty;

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
