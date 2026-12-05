import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../i18n.dart';

/// Stats page: 7d / 30d / all selector, KPI cards, stacked daily bar chart,
/// and breakdowns by agent, topic, and payment type.
class StatsPage extends StatelessWidget {
  const StatsPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final stats = state.statsData;
    final totals = stats['totals'] is Map
        ? Map<String, Object?>.from(stats['totals'] as Map)
        : const <String, Object?>{};
    final worksCount = (totals['works'] as num?)?.toInt() ?? 0;
    final activeSeconds = (totals['active_seconds'] as num?)?.toInt() ?? 0;
    final inTok = totals['input_tokens'] as int?;
    final outTok = totals['output_tokens'] as int?;
    final costUsd = (totals['cost_usd'] as num?)?.toDouble();

    final byAgent = (stats['by_agent'] as List? ?? const []).cast<Map<String, Object?>>();
    final byTopic = (stats['by_topic'] as List? ?? const []).cast<Map<String, Object?>>();
    final byBilling = (stats['by_billing'] as List? ?? const []).cast<Map<String, Object?>>();
    final dailyRaw = (stats['daily'] as List? ?? const []).cast<Map<String, Object?>>();
    final barCount = state.statsPeriod == '7d' ? 7 : 30;
    final chart = computeDailyBars(dailyRaw, barCount);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 680;

        final kpis = <Widget>[
          _KpiCard(label: i18n.tr('kpiTasks'), value: '$worksCount'),
          _KpiCard(
            label: i18n.tr('kpiTime'),
            value: i18n.formatDuration(activeSeconds),
          ),
          if (inTok != null || outTok != null)
            _KpiCard(
              label: i18n.tr('kpiTokens'),
              value: '${inTok ?? 0} in / ${outTok ?? 0} out',
            ),
          if (costUsd != null)
            _KpiCard(
              label: i18n.tr('kpiCost'),
              value: '\$${costUsd.toStringAsFixed(2)}',
            ),
        ];

        final agentCard = _BreakdownCard(
          title: i18n.tr('byAgent'),
          rows: byAgent,
          i18n: i18n,
          colorForKey: (k) => Color(agentColorValue(k)),
        );
        final topicCard = _BreakdownCard(
          title: i18n.tr('byTopic'),
          rows: byTopic,
          i18n: i18n,
          colorForKey: (_) => scheme.primary,
        );
        final billingCard = _BillingBreakdownCard(
          title: i18n.tr('byBilling'),
          rows: byBilling,
          i18n: i18n,
        );

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(value: '7d', label: Text(i18n.tr('days7'))),
                      ButtonSegment(value: '30d', label: Text(i18n.tr('days30'))),
                      ButtonSegment(value: 'all', label: Text(i18n.tr('allTime'))),
                    ],
                    selected: {state.statsPeriod},
                    onSelectionChanged: (sel) => state.setStatsPeriod(sel.first),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (worksCount == 0)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      i18n.tr('noStats'),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else ...[
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final card in kpis)
                      SizedBox(
                        width: wide ? (constraints.maxWidth - 32 - 30) / 4 : (constraints.maxWidth - 42) / 2,
                        child: card,
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.tr('dailyActivity'),
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 140,
                          child: _DailyBarChart(
                            bars: chart.bars,
                            maxSeconds: chart.maxSeconds,
                            i18n: i18n,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: agentCard),
                      const SizedBox(width: 12),
                      Expanded(child: topicCard),
                    ],
                  )
                else ...[
                  agentCard,
                  const SizedBox(height: 12),
                  topicCard,
                ],
                const SizedBox(height: 12),
                billingCard,
              ],
            ],
          ),
        );
      },
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DailyBarChart extends StatelessWidget {
  const _DailyBarChart({
    required this.bars,
    required this.maxSeconds,
    required this.i18n,
  });

  final List<DailyBarEntry> bars;
  final int maxSeconds;
  final AiMonitorI18n i18n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final denom = maxSeconds > 0 ? maxSeconds : 1;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < bars.length; i++)
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: bars.length > 14 ? 1.5 : 4),
              child: Tooltip(
                message: '${bars[i].day}: ${i18n.formatDuration(bars[i].total)}',
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: bars[i].total == 0
                            ? Container(
                                height: 3,
                                decoration: BoxDecoration(
                                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              )
                            : FractionallySizedBox(
                                heightFactor: (bars[i].total / denom).clamp(0.06, 1.0),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      for (final part in bars[i].parts)
                                        Expanded(
                                          flex: part.seconds > 0 ? part.seconds : 1,
                                          child: Container(color: Color(part.colorValue)),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ),
                    if (bars.length <= 7 || i == 0 || i == bars.length - 1 || i % 7 == 0) ...[
                      const SizedBox(height: 4),
                      Text(
                        bars[i].day.length >= 10 ? bars[i].day.substring(5) : bars[i].day,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          fontSize: 10,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ] else
                      const SizedBox(height: 18),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _BreakdownCard extends StatelessWidget {
  const _BreakdownCard({
    required this.title,
    required this.rows,
    required this.i18n,
    required this.colorForKey,
  });

  final String title;
  final List<Map<String, Object?>> rows;
  final AiMonitorI18n i18n;
  final Color Function(String key) colorForKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            for (final row in rows) ...[
              _ShareRow(
                label: (row['key'] ?? 'unknown').toString(),
                works: (row['works'] as num?)?.toInt() ?? 0,
                seconds: (row['active_seconds'] as num?)?.toInt() ?? 0,
                share: (row['share'] as num?)?.toDouble() ?? 0.0,
                barColor: colorForKey((row['key'] ?? '').toString()),
                trackColor: scheme.surfaceContainerHighest,
                i18n: i18n,
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

class _ShareRow extends StatelessWidget {
  const _ShareRow({
    required this.label,
    required this.works,
    required this.seconds,
    required this.share,
    required this.barColor,
    required this.trackColor,
    required this.i18n,
  });

  final String label;
  final int works;
  final int seconds;
  final double share;
  final Color barColor;
  final Color trackColor;
  final AiMonitorI18n i18n;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '$works · ${i18n.formatDuration(seconds)}',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: share.clamp(0.0, 1.0),
            minHeight: 6,
            backgroundColor: trackColor,
            valueColor: AlwaysStoppedAnimation<Color>(barColor),
          ),
        ),
      ],
    );
  }
}

class _BillingBreakdownCard extends StatelessWidget {
  const _BillingBreakdownCard({
    required this.title,
    required this.rows,
    required this.i18n,
  });

  final String title;
  final List<Map<String, Object?>> rows;
  final AiMonitorI18n i18n;

  String _label(Map<String, Object?> row) {
    final key = (row['key'] ?? 'unset').toString();
    final plan = row['plan']?.toString();
    final dur = i18n.formatDuration((row['active_seconds'] as num?)?.toInt() ?? 0);
    final cost = row['cost_usd'] is num
        ? (row['cost_usd'] as num).toDouble().toStringAsFixed(2)
        : null;
    return switch (key) {
      'subscription' => (plan != null && plan.isNotEmpty)
          ? i18n.tr('billLineSubPlan', [dur, plan])
          : i18n.tr('billLineSub', [dur]),
      'per_use' => cost != null
          ? i18n.tr('billLinePerUseCost', [dur, cost])
          : i18n.tr('billLinePerUse', [dur]),
      'local' => i18n.tr('billLineLocal', [dur]),
      'free' => i18n.tr('billLineFree', [dur]),
      _ => i18n.tr('billLineUnset', [dur]),
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _label(row),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Text(
                      i18n.trn('worksN', (row['works'] as num?)?.toInt() ?? 0),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
            Text(
              i18n.tr('billingDisclaimer'),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
