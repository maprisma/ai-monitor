import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../i18n.dart';
import 'group_visuals.dart';

/// Collapsible card summarizing a cluster of tasks sharing a topic family
/// (e.g. "Maprisma" grouping "Maprisma Settings", "Maprisma Screenshot", …).
class TopicGroupCard extends StatelessWidget {
  const TopicGroupCard({
    super.key,
    required this.cluster,
    required this.expanded,
    required this.onToggle,
    required this.groupColor,
    required this.i18n,
    required this.itemBuilder,
    this.twoColumns = false,
  });

  final TopicWorkCluster cluster;
  final bool expanded;
  final VoidCallback onToggle;
  final Color groupColor;
  final AiMonitorI18n i18n;
  final Widget Function(Map<String, Object?> work) itemBuilder;
  final bool twoColumns;

  String _shortSubTopic(String sub) {
    final prefix = '${cluster.label} ';
    if (sub.length > prefix.length &&
        sub.toLowerCase().startsWith(prefix.toLowerCase())) {
      return sub.substring(prefix.length).trim();
    }
    return sub;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subTopics = cluster.subTopics;
    final showSubPills = subTopics.length > 1;
    final previewSubs = showSubPills ? subTopics.take(3).toList() : const <String>[];
    final extraSubs = showSubPills && subTopics.length > 3 ? subTopics.length - 3 : 0;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('topic-group-header-${cluster.id}'),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      GroupDot(color: groupColor, size: 8),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          cluster.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: groupColor.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          i18n.trn('worksN', cluster.totalWorks),
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        i18n.formatDuration(cluster.totalSeconds),
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                  if (showSubPills || cluster.agents.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final sub in previewSubs)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              _shortSubTopic(sub),
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        if (extraSubs > 0)
                          Text(
                            '+$extraSubs',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        for (final agent in cluster.agents.take(8))
                          Tooltip(
                            message: agent,
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: Color(agentColorValue(agent)),
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        if (cluster.agents.length > 8)
                          Text(
                            '+${cluster.agents.length - 8}',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          Visibility(
            visible: expanded,
            maintainState: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: twoColumns && cluster.works.length > 1
                      ? LayoutBuilder(
                          builder: (context, box) {
                            final cardWidth = ((box.maxWidth - 10) / 2).clamp(200.0, double.infinity);
                            return Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                for (final w in cluster.works)
                                  SizedBox(
                                    width: cardWidth,
                                    child: itemBuilder(w),
                                  ),
                              ],
                            );
                          },
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < cluster.works.length; i++) ...[
                              if (i > 0) const SizedBox(height: 8),
                              itemBuilder(cluster.works[i]),
                            ],
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
