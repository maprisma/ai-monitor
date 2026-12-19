import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../i18n.dart';
import '../widgets/group_visuals.dart';
import '../widgets/impact_dialogs.dart';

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
    final cacheReadTok = totals['cache_read_tokens'] as int?;
    final cacheWriteTok = totals['cache_write_tokens'] as int?;
    final reasoningTok = totals['reasoning_tokens'] as int?;
    final worksWithTokens = (totals['works_with_tokens'] as num?)?.toInt() ?? 0;
    final costUsd = (totals['cost_usd'] as num?)?.toDouble();
    final hasAnyTokens =
        inTok != null ||
        outTok != null ||
        cacheReadTok != null ||
        cacheWriteTok != null ||
        reasoningTok != null;

    final byAgent = (stats['by_agent'] as List? ?? const []).cast<Map<String, Object?>>();
    final byTopic = (stats['by_topic'] as List? ?? const []).cast<Map<String, Object?>>();
    final byBilling = (stats['by_billing'] as List? ?? const []).cast<Map<String, Object?>>();
    final dailyRaw = (stats['daily'] as List? ?? const []).cast<Map<String, Object?>>();
    final barCount = state.statsPeriod == '7d' ? 7 : 30;
    final byGroup = (stats['by_group'] as List? ?? const []).cast<Map<String, Object?>>();
    final weekly = (stats['group_weekly'] as List? ?? const []).cast<Map<String, Object?>>();
    final trend = (stats['group_trend'] as List? ?? const []).cast<Map<String, Object?>>();
    final groupAgent = (stats['group_agent'] as List? ?? const []).cast<Map<String, Object?>>();
    final colorByGroup = state.statsColorBy == 'group';
    final effectiveMetric = state.isDeveloperMode ? state.statsMetric : 'time';
    final metricChart = _buildMetricBars(
      dailyRaw,
      barCount,
      state,
      metric: effectiveMetric,
      colorByGroup: colorByGroup,
    );
    final chartTitle = switch (effectiveMetric) {
      'tokens' =>
        state.statsPeriod == 'all'
            ? i18n.tr('dailyTokensLast30')
            : i18n.tr('dailyTokens'),
      'cost' =>
        state.statsPeriod == 'all'
            ? i18n.tr('dailyCostLast30')
            : i18n.tr('dailyCost'),
      _ =>
        state.statsPeriod == 'all'
            ? i18n.tr('dailyActivityLast30')
            : i18n.tr('dailyActivity'),
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 680;

        final kpis = <Widget>[
          _KpiCard(label: i18n.tr('kpiTasks'), value: '$worksCount'),
          _KpiCard(
            label: i18n.tr('kpiTime'),
            value: i18n.formatDuration(activeSeconds),
          ),
          if (state.isDeveloperMode && hasAnyTokens)
            _KpiCard(
              key: const ValueKey('stats-kpi-tokens'),
              label: i18n.tr('kpiTokens'),
              value: _formatTokenPair(inTok, outTok),
              subtitle: i18n.tr('statsTokenCoverage', [worksWithTokens, worksCount]),
              tooltip: _formatTokenPairExact(
                inTok,
                outTok,
                i18n: i18n,
                cacheReadTok: cacheReadTok,
                cacheWriteTok: cacheWriteTok,
                reasoningTok: reasoningTok,
                worksWithTokens: worksWithTokens,
                worksCount: worksCount,
              ),
            ),
          if (state.isDeveloperMode && costUsd != null)
            _KpiCard(
              label: i18n.tr('kpiCost'),
              value: '\$${costUsd.toStringAsFixed(2)}',
            ),
        ];

        final agentCard = _BreakdownCard(
          title: i18n.tr('byAgent'),
          rows: byAgent,
          i18n: i18n,
          colorForRow: (r) => Color(agentColorValue(r['key'])),
        );
        final topicCard = _TopicBreakdownCard(
          title: i18n.tr('byTopic'),
          rows: byTopic,
          state: state,
          totalSeconds: activeSeconds,
          totalWorks: worksCount,
        );
        final groupCard = _GroupBreakdownCard(rows: byGroup, state: state);
        final weeklyCard = _WeeklyGroupsCard(weeks: weekly, state: state);
        final trendCard = _TrendCard(
          rows: trend,
          state: state,
          // §10: "all" compares the last 30 days with the 30 before.
          windowDays: state.statsPeriod == 'all' ? allTrendDays : null,
        );
        final groupAgentCard = _GroupAgentCard(rows: groupAgent, state: state);
        final billingCard = _BillingBreakdownCard(
          title: i18n.tr('byBilling'),
          rows: byBilling,
          i18n: i18n,
          developerMode: state.isDeveloperMode,
        );

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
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
                  SizedBox(
                    key: const ValueKey('stats-group-filter'),
                    width: 190,
                    child: DropdownButtonFormField<String?>(
                      key: ValueKey(
                        'sgf-${state.statsGroup}-${state.topicGroups.ids.join(',')}',
                      ),
                      isExpanded: true,
                      initialValue: state.statsGroup,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(i18n.tr('allGroups'), overflow: TextOverflow.ellipsis),
                        ),
                        ...groupMenuItems(state),
                      ],
                      onChanged: state.setStatsGroup,
                    ),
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
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Text(
                                chartTitle,
                                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (state.isDeveloperMode)
                                  SegmentedButton<String>(
                                    key: const ValueKey('stats-metric-toggle'),
                                    showSelectedIcon: false,
                                    style: const ButtonStyle(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    segments: [
                                      ButtonSegment(
                                        value: 'time',
                                        label: Text(i18n.tr('statsMetricTime')),
                                      ),
                                      ButtonSegment(
                                        value: 'tokens',
                                        label: Text(i18n.tr('statsMetricTokens')),
                                      ),
                                      ButtonSegment(
                                        value: 'cost',
                                        label: Text(i18n.tr('statsMetricCost')),
                                      ),
                                    ],
                                    selected: {effectiveMetric},
                                    onSelectionChanged: (sel) =>
                                        state.setStatsMetric(sel.first),
                                  ),
                                SegmentedButton<String>(
                                  key: const ValueKey('stats-colour-toggle'),
                                  showSelectedIcon: false,
                                  style: const ButtonStyle(
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  segments: [
                                    ButtonSegment(
                                      value: 'agent',
                                      label: Text(i18n.tr('colourByAgent')),
                                    ),
                                    ButtonSegment(
                                      value: 'group',
                                      label: Text(i18n.tr('colourByGroup')),
                                    ),
                                  ],
                                  selected: {state.statsColorBy},
                                  onSelectionChanged: (sel) =>
                                      state.setStatsColorBy(sel.first),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 140,
                          child: effectiveMetric != 'time' && metricChart.maxValue <= 0
                              ? Center(
                                  key: const ValueKey('stats-metric-empty'),
                                  child: Text(
                                    effectiveMetric == 'tokens'
                                        ? i18n.tr('statsNoReportedTokens')
                                        : i18n.tr('statsNoReportedCost'),
                                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                )
                              : _DailyBarChart(
                                  bars: metricChart.bars,
                                  maxValue: metricChart.maxValue,
                                  formatValue: (v) =>
                                      _formatMetricValue(v, effectiveMetric, i18n),
                                  i18n: i18n,
                                  onSelectDay: (day) => state.openHistoryForDay(
                                    day,
                                    group: state.statsGroup,
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (state.isDeveloperMode && state.impactEstimatesOn) ...[
                  const SizedBox(height: 12),
                  _ImpactEstimateCard(
                    key: const ValueKey('stats-impact-card'),
                    estimate: estimateImpact(totals, state.impactFactors),
                    state: state,
                  ),
                ],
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
                groupCard,
                const SizedBox(height: 12),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: weeklyCard),
                      const SizedBox(width: 12),
                      Expanded(child: trendCard),
                    ],
                  )
                else ...[
                  weeklyCard,
                  const SizedBox(height: 12),
                  trendCard,
                ],
                if (state.isDeveloperMode) ...[
                  const SizedBox(height: 12),
                  groupAgentCard,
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
  const _KpiCard({
    super.key,
    required this.label,
    required this.value,
    this.subtitle,
    this.tooltip,
  });

  final String label;
  final String value;
  final String? subtitle;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final card = Card(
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
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                subtitle!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return tooltip == null ? card : Tooltip(message: tooltip!, child: card);
  }
}

class _ImpactEstimateCard extends StatelessWidget {
  const _ImpactEstimateCard({
    super.key,
    required this.estimate,
    required this.state,
  });

  final ImpactEstimate estimate;
  final AppState state;

  String _fmtEnergy(double wh) {
    if (wh >= 1000) return '${(wh / 1000).toStringAsFixed(2)} kWh';
    if (wh == 0) return '0 Wh';
    if (wh < 0.1) return '${wh.toStringAsFixed(3)} Wh';
    if (wh < 10) return '${wh.toStringAsFixed(2)} Wh';
    return '${wh.toStringAsFixed(1)} Wh';
  }

  String _fmtWater(double ml) {
    if (ml >= 1000) return '${(ml / 1000).toStringAsFixed(2)} L';
    if (ml == 0) return '0 mL';
    if (ml < 0.1) return '${ml.toStringAsFixed(3)} mL';
    if (ml < 10) return '${ml.toStringAsFixed(2)} mL';
    return '${ml.toStringAsFixed(1)} mL';
  }

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;

    Widget tile(String label, String mid, String range) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              mid,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Text(
              range,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  i18n.tr('impactCardTitle'),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('stats-impact-sources-btn'),
                  onPressed: () => openImpactSourcesDialog(context, state),
                  icon: const Icon(Icons.menu_book_outlined, size: 15),
                  label: Text(i18n.tr('impactSourcesBtn')),
                ),
              ],
            ),
            Text(
              i18n.tr('impactCoverage', [
                estimate.coveredWorks,
                estimate.totalWorks,
              ]),
              key: const ValueKey('stats-impact-coverage'),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            if (!estimate.hasEstimate)
              Text(
                i18n.tr('impactNoCoveredTokens'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              LayoutBuilder(
                builder: (context, box) {
                  final wide = box.maxWidth >= 560;
                  final tiles = [
                    tile(
                      i18n.tr('impactEnergyLabel'),
                      _fmtEnergy(estimate.energyWh.mid),
                      '${_fmtEnergy(estimate.energyWh.low)}–${_fmtEnergy(estimate.energyWh.high)}',
                    ),
                    tile(
                      i18n.tr('impactDirectWaterLabel'),
                      _fmtWater(estimate.directWaterMl.mid),
                      '${_fmtWater(estimate.directWaterMl.low)}–${_fmtWater(estimate.directWaterMl.high)}',
                    ),
                    tile(
                      i18n.tr('impactIndirectWaterLabel'),
                      _fmtWater(estimate.indirectWaterMl.mid),
                      '${_fmtWater(estimate.indirectWaterMl.low)}–${_fmtWater(estimate.indirectWaterMl.high)}',
                    ),
                  ];
                  if (wide) {
                    return Row(
                      children: [
                        for (var i = 0; i < tiles.length; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          Expanded(child: tiles[i]),
                        ],
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < tiles.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        tiles[i],
                      ],
                    ],
                  );
                },
              ),
            const SizedBox(height: 8),
            Text(
              i18n.tr('impactDisclaimer', [estimate.factorVersion]),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontSize: 10.5,
              ),
            ),
            if (estimate.hasEstimate && estimate.cacheOverlapUncertain) ...[
              const SizedBox(height: 4),
              Text(
                i18n.tr('impactCacheCaveat'),
                key: const ValueKey('stats-impact-cache-caveat'),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontSize: 10.5,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DailyBarChart extends StatelessWidget {
  const _DailyBarChart({
    required this.bars,
    required this.maxValue,
    required this.formatValue,
    required this.i18n,
    this.onSelectDay,
  });

  final List<_MetricBarEntry> bars;
  final double maxValue;
  final String Function(double value) formatValue;
  final AiMonitorI18n i18n;
  final void Function(String day)? onSelectDay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final denom = maxValue > 0 ? maxValue : 1.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < bars.length; i++)
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: bars.length > 14 ? 1.5 : 4),
              child: Builder(
                builder: (context) {
                  final bar = bars[i];
                  final clickable = bar.total > 0 && onSelectDay != null;
                  final tip = clickable
                      ? '${bar.day}: ${formatValue(bar.total)}\n${i18n.tr('statsBarOpenDayHint')}'
                      : '${bar.day}: ${formatValue(bar.total)}';
                  final content = Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: bar.total <= 0
                              ? Container(
                                  height: 3,
                                  decoration: BoxDecoration(
                                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                )
                              : FractionallySizedBox(
                                  heightFactor: (bar.total / denom).clamp(0.06, 1.0),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        for (final part in bar.parts)
                                          Expanded(
                                            flex: part.flexWeight > 0 ? part.flexWeight : 1,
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
                          bar.day.length >= 10 ? bar.day.substring(5) : bar.day,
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
                  );
                  return Tooltip(
                    message: tip,
                    child: clickable
                        ? InkWell(
                            key: ValueKey('stats-day-bar-${bar.day}'),
                            borderRadius: BorderRadius.circular(4),
                            onTap: () => onSelectDay!(bar.day),
                            child: content,
                          )
                        : content,
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _TopicBreakdownCard extends StatefulWidget {
  const _TopicBreakdownCard({
    required this.title,
    required this.rows,
    required this.state,
    required this.totalSeconds,
    required this.totalWorks,
  });

  final String title;
  final List<Map<String, Object?>> rows;
  final AppState state;
  final int totalSeconds;
  final int totalWorks;

  @override
  State<_TopicBreakdownCard> createState() => _TopicBreakdownCardState();
}

class _TopicBreakdownCardState extends State<_TopicBreakdownCard> {
  final Set<String> _open = <String>{};

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final i18n = widget.state.i18n;
    final clusters = clusterTopicStats(
      widget.rows,
      totalSeconds: widget.totalSeconds,
      totalWorks: widget.totalWorks,
    );
    final rowSeconds = widget.rows.fold<int>(
      0,
      (sum, r) => sum + ((r['active_seconds'] as num?)?.toInt() ?? 0),
    );
    final rowWorks = widget.rows.fold<int>(
      0,
      (sum, r) => sum + ((r['works'] as num?)?.toInt() ?? 0),
    );
    final grandSeconds = widget.totalSeconds >= rowSeconds ? widget.totalSeconds : rowSeconds;
    final grandWorks = widget.totalWorks >= rowWorks ? widget.totalWorks : rowWorks;

    double subShare(Map<String, Object?> r) {
      final secs = (r['active_seconds'] as num?)?.toInt() ?? 0;
      final w = (r['works'] as num?)?.toInt() ?? 0;
      if (grandSeconds > 0) return (secs / grandSeconds).clamp(0.0, 1.0);
      if (grandWorks > 0) return (w / grandWorks).clamp(0.0, 1.0);
      return 0.0;
    }

    return Card(
      key: const ValueKey('stats-by-topic'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            for (final c in clusters) ...[
              if (c.rows.length == 1)
                _ShareRow(
                  label: (c.rows.first['key'] ?? c.label).toString(),
                  works: c.works,
                  seconds: c.activeSeconds,
                  share: c.share,
                  barColor: Color(widget.state.groupColorValue(c.group)),
                  trackColor: scheme.surfaceContainerHighest,
                  i18n: i18n,
                  inputTokens: (c.rows.first['input_tokens'] as num?)?.toInt(),
                  outputTokens: (c.rows.first['output_tokens'] as num?)?.toInt(),
                  showTokens: widget.state.isDeveloperMode,
                )
              else ...[
                InkWell(
                  key: ValueKey('stats-topic-cluster-${c.id}'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => setState(() {
                    if (!_open.add(c.id)) _open.remove(c.id);
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _open.contains(c.id)
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                c.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${c.rows.length}',
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const Spacer(),
                            const SizedBox(width: 8),
                            Text(
                              _topicMetricsText(
                                works: c.works,
                                seconds: c.activeSeconds,
                                i18n: i18n,
                                tokens: widget.state.isDeveloperMode
                                    ? _sumRowTokens(c.rows)
                                    : null,
                              ),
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
                            value: c.share.clamp(0.0, 1.0),
                            minHeight: 6,
                            backgroundColor: scheme.surfaceContainerHighest,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Color(widget.state.groupColorValue(c.group)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_open.contains(c.id))
                  Padding(
                    padding: const EdgeInsets.only(left: 20, top: 6, bottom: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final r in c.rows) ...[
                          _ShareRow(
                            label: (r['key'] ?? defaultTopic).toString(),
                            works: (r['works'] as num?)?.toInt() ?? 0,
                            seconds: (r['active_seconds'] as num?)?.toInt() ?? 0,
                            share: subShare(r),
                            barColor: Color(widget.state.groupColorValue(groupIdOf(r)))
                                .withValues(alpha: 0.75),
                            trackColor: scheme.surfaceContainerHighest,
                            i18n: i18n,
                            inputTokens: (r['input_tokens'] as num?)?.toInt(),
                            outputTokens: (r['output_tokens'] as num?)?.toInt(),
                            showTokens: widget.state.isDeveloperMode,
                          ),
                          const SizedBox(height: 6),
                        ],
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

class _BreakdownCard extends StatelessWidget {
  const _BreakdownCard({
    required this.title,
    required this.rows,
    required this.i18n,
    required this.colorForRow,
  });

  final String title;
  final List<Map<String, Object?>> rows;
  final AiMonitorI18n i18n;
  final Color Function(Map<String, Object?> row) colorForRow;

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
                barColor: colorForRow(row),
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

int? _sumRowTokens(List<Map<String, Object?>> rows) {
  var total = 0;
  var any = false;
  for (final r in rows) {
    final inTok = (r['input_tokens'] as num?)?.toInt();
    final outTok = (r['output_tokens'] as num?)?.toInt();
    if (inTok != null || outTok != null) {
      any = true;
      total += (inTok ?? 0) + (outTok ?? 0);
    }
  }
  return any && total > 0 ? total : null;
}

String _formatCompactCount(int total) {
  if (total < 1000) return '$total';
  if (total < 1000000) {
    final k = total / 1000.0;
    return '${k.toStringAsFixed(total >= 10000 ? 0 : 1)}k';
  }
  return '${(total / 1000000.0).toStringAsFixed(1)}M';
}

String _formatCompactTokens(int total) => '${_formatCompactCount(total)} tok';

String _formatTokenPair(int? inTok, int? outTok) {
  final inStr = inTok == null ? '—' : _formatCompactCount(inTok);
  final outStr = outTok == null ? '—' : _formatCompactCount(outTok);
  return '$inStr in / $outStr out';
}

String _formatTokenPairExact(
  int? inTok,
  int? outTok, {
  AiMonitorI18n? i18n,
  int? cacheReadTok,
  int? cacheWriteTok,
  int? reasoningTok,
  int? worksWithTokens,
  int? worksCount,
}) {
  final inStr = inTok == null ? 'not reported' : '$inTok';
  final outStr = outTok == null ? 'not reported' : '$outTok';
  final lines = <String>['$inStr in / $outStr out'];
  if (i18n != null && (cacheReadTok != null || cacheWriteTok != null)) {
    lines.add(
      i18n.tr('statsTokensCacheExact', [
        cacheReadTok?.toString() ?? 'not reported',
        cacheWriteTok?.toString() ?? 'not reported',
      ]),
    );
  }
  if (i18n != null && reasoningTok != null) {
    lines.add(i18n.tr('statsTokensReasoningExact', [reasoningTok]));
  }
  if (i18n != null && worksWithTokens != null && worksCount != null) {
    lines.add(i18n.tr('statsTokenCoverage', [worksWithTokens, worksCount]));
  }
  return lines.join('\n');
}

String _topicMetricsText({
  required int works,
  required int seconds,
  required AiMonitorI18n i18n,
  int? tokens,
}) {
  final base = '$works · ${i18n.formatDuration(seconds)}';
  if (tokens == null || tokens <= 0) return base;
  return '$base · ${_formatCompactTokens(tokens)}';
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
    this.inputTokens,
    this.outputTokens,
    this.showTokens = false,
  });

  final String label;
  final int works;
  final int seconds;
  final double share;
  final Color barColor;
  final Color trackColor;
  final AiMonitorI18n i18n;
  final int? inputTokens;
  final int? outputTokens;
  final bool showTokens;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totalTokens = showTokens && (inputTokens != null || outputTokens != null)
        ? (inputTokens ?? 0) + (outputTokens ?? 0)
        : null;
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
              _topicMetricsText(
                works: works,
                seconds: seconds,
                i18n: i18n,
                tokens: totalTokens,
              ),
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
    required this.developerMode,
  });

  final String title;
  final List<Map<String, Object?>> rows;
  final AiMonitorI18n i18n;
  final bool developerMode;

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
      'per_use' => (developerMode && cost != null)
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

/// Daily bars coloured by topic group (from `daily[].by_group`).
typedef _MetricBarPart = ({String key, double value, int flexWeight, int colorValue});
typedef _MetricBarEntry = ({String day, double total, List<_MetricBarPart> parts});

String _formatMetricValue(double value, String metric, AiMonitorI18n i18n) {
  return switch (metric) {
    'tokens' => value <= 0 ? '0 tok' : _formatCompactTokens(value.round()),
    'cost' =>
      value <= 0 ? '\$0.00' : '\$${value.toStringAsFixed(value < 0.01 ? 4 : 2)}',
    _ => i18n.formatDuration(value.round()),
  };
}

({List<_MetricBarEntry> bars, double maxValue}) _buildMetricBars(
  List<Map<String, Object?>> daily,
  int count,
  AppState state, {
  required String metric,
  required bool colorByGroup,
}) {
  if (metric == 'time') {
    final timeChart = colorByGroup
        ? _groupDailyBars(daily, count, state)
        : computeDailyBars(daily, count);
    return (
      bars: timeChart.bars
          .map(
            (b) => (
              day: b.day,
              total: b.total.toDouble(),
              parts: b.parts
                  .map(
                    (p) => (
                      key: p.agent,
                      value: p.seconds.toDouble(),
                      flexWeight: p.seconds > 0 ? p.seconds : 1,
                      colorValue: p.colorValue,
                    ),
                  )
                  .toList(),
            ),
          )
          .toList(),
      maxValue: timeChart.maxSeconds.toDouble(),
    );
  }

  final isCost = metric == 'cost';
  final totalKey = isCost ? 'cost_usd' : 'tokens';
  final breakdownKey = isCost
      ? (colorByGroup ? 'cost_by_group' : 'cost_by_agent')
      : (colorByGroup ? 'tokens_by_group' : 'tokens_by_agent');
  final slice = daily.length > count ? daily.sublist(daily.length - count) : daily;
  final order = state.groupIdsWithUncategorised;
  var maxVal = 0.0;
  final bars = <_MetricBarEntry>[];

  for (final d in slice) {
    final raw = d[breakdownKey];
    final parts = <_MetricBarPart>[];
    if (raw is Map) {
      final keys = raw.keys.map((k) => k.toString()).toList();
      if (colorByGroup) {
        keys.sort((a, b) => order.indexOf(a).compareTo(order.indexOf(b)));
        for (final id in keys.reversed) {
          final v = raw[id];
          final numVal = v is num && v.isFinite && v > 0 ? v.toDouble() : 0.0;
          if (numVal > 0) {
            final weight = isCost
                ? (numVal * 1000000).round().clamp(1, 1000000000)
                : numVal.round().clamp(1, 1000000000);
            parts.add((
              key: id,
              value: numVal,
              flexWeight: weight,
              colorValue: state.groupColorValue(id),
            ));
          }
        }
      } else {
        keys.sort();
        for (final agent in keys) {
          final v = raw[agent];
          final numVal = v is num && v.isFinite && v > 0 ? v.toDouble() : 0.0;
          if (numVal > 0) {
            final weight = isCost
                ? (numVal * 1000000).round().clamp(1, 1000000000)
                : numVal.round().clamp(1, 1000000000);
            parts.add((
              key: agent,
              value: numVal,
              flexWeight: weight,
              colorValue: agentColorValue(agent),
            ));
          }
        }
      }
    }
    final rawTotal = d[totalKey];
    final total = rawTotal is num && rawTotal.isFinite && rawTotal > 0
        ? rawTotal.toDouble()
        : 0.0;
    if (total > maxVal) maxVal = total;
    bars.add((day: (d['day'] ?? '').toString(), total: total, parts: parts));
  }
  return (bars: bars, maxValue: maxVal);
}

({List<DailyBarEntry> bars, int maxSeconds}) _groupDailyBars(
  List<Map<String, Object?>> daily,
  int count,
  AppState state,
) {
  final slice = daily.length > count ? daily.sublist(daily.length - count) : daily;
  final order = state.groupIdsWithUncategorised;
  var maxSeconds = 0;
  final bars = <DailyBarEntry>[];
  for (final d in slice) {
    final raw = d['by_group'];
    final parts = <DailyBarPart>[];
    if (raw is Map) {
      final ids = raw.keys.map((k) => k.toString()).toList()
        ..sort((a, b) => order.indexOf(a).compareTo(order.indexOf(b)));
      for (final id in ids.reversed) {
        final v = raw[id];
        final secs = v is num && v > 0 ? v.toInt() : 0;
        if (secs > 0) {
          parts.add((agent: id, seconds: secs, colorValue: state.groupColorValue(id)));
        }
      }
    }
    final rawTotal = d['active_seconds'];
    final total = rawTotal is num && rawTotal > 0 ? rawTotal.toInt() : 0;
    if (total > maxSeconds) maxSeconds = total;
    bars.add((day: (d['day'] ?? '').toString(), total: total, parts: parts));
  }
  return (bars: bars, maxSeconds: maxSeconds);
}

class _CardTitle extends StatelessWidget {
  const _CardTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
  );
}

/// "By group": bar + share per group, expandable to its top topics.
class _GroupBreakdownCard extends StatefulWidget {
  const _GroupBreakdownCard({required this.rows, required this.state});

  final List<Map<String, Object?>> rows;
  final AppState state;

  @override
  State<_GroupBreakdownCard> createState() => _GroupBreakdownCardState();
}

class _GroupBreakdownCardState extends State<_GroupBreakdownCard> {
  final Set<String> _open = <String>{};

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('stats-by-group'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardTitle(i18n.tr('byGroup')),
            const SizedBox(height: 10),
            for (final row in widget.rows) ...[
              () {
                final id = (row['id'] ?? uncategorisedGroupId).toString();
                final color = Color(state.groupColorValue(id));
                final topics = (row['topics'] as List? ?? const [])
                    .cast<Map<String, Object?>>();
                final open = _open.contains(id);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    InkWell(
                      key: ValueKey('stats-group-row-$id'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: topics.isEmpty
                          ? null
                          : () => setState(() => open ? _open.remove(id) : _open.add(id)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: GroupLabel(
                                    state: state,
                                    id: id,
                                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${(((row['share'] as num?)?.toDouble() ?? 0) * 100).round()}% · '
                                  '${i18n.formatDuration((row['active_seconds'] as num?)?.toInt() ?? 0)}',
                                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                if (topics.isNotEmpty)
                                  Tooltip(
                                    message: i18n.tr(open ? 'hideTopics' : 'showTopics'),
                                    child: Icon(
                                      open ? Icons.expand_less : Icons.expand_more,
                                      size: 16,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: ((row['share'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
                                minHeight: 6,
                                backgroundColor: scheme.surfaceContainerHighest,
                                valueColor: AlwaysStoppedAnimation<Color>(color),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (open)
                      for (final t in topics)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 4, 0, 0),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  (t['topic'] ?? '').toString(),
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                              Text(
                                '${(t['works'] as num?)?.toInt() ?? 0} · '
                                '${i18n.formatDuration((t['seconds'] as num?)?.toInt() ?? 0)}',
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                    const SizedBox(height: 8),
                  ],
                );
              }(),
            ],
          ],
        ),
      ),
    );
  }
}

/// "Groups by week": one stacked bar per ISO week.
class _WeeklyGroupsCard extends StatelessWidget {
  const _WeeklyGroupsCard({required this.weeks, required this.state});

  final List<Map<String, Object?>> weeks;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final shown = weeks.length > 12 ? weeks.sublist(weeks.length - 12) : weeks;
    var maxSecs = 1;
    for (final w in shown) {
      final v = (w['active_seconds'] as num?)?.toInt() ?? 0;
      if (v > maxSecs) maxSecs = v;
    }
    final order = state.groupIdsWithUncategorised;
    return Card(
      key: const ValueKey('stats-groups-by-week'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardTitle(i18n.tr('groupsByWeek')),
            const SizedBox(height: 12),
            SizedBox(
              height: 120,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final w in shown)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Tooltip(
                          message:
                              '${i18n.tr('weekN', [(w['week'] ?? '').toString()])}: '
                              '${i18n.formatDuration((w['active_seconds'] as num?)?.toInt() ?? 0)}',
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: FractionallySizedBox(
                                    heightFactor:
                                        (((w['active_seconds'] as num?)?.toInt() ?? 0) / maxSecs)
                                            .clamp(0.04, 1.0),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: Column(
                                        children: [
                                          for (final id in (((w['by_group'] as Map?) ?? const {})
                                                  .entries
                                                  .where((e) => ((e.value as num?) ?? 0) > 0)
                                                  .map((e) => e.key.toString())
                                                  .toList()
                                                ..sort((a, b) => order
                                                    .indexOf(b)
                                                    .compareTo(order.indexOf(a)))))
                                            Expanded(
                                              flex: (((w['by_group'] as Map)[id] as num?)?.toInt() ?? 1)
                                                  .clamp(1, 1 << 30),
                                              child: Container(
                                                color: Color(state.groupColorValue(id)),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              // Shrinks instead of being cut when 12 weeks share a
                              // narrow card (round 2, finding c).
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  (w['week'] ?? '').toString().split('-').last,
                                  key: ValueKey('stats-week-label-${w['week']}'),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                    fontSize: 10,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "This period vs last": time per group now and in the period before.
class _TrendCard extends StatelessWidget {
  const _TrendCard({required this.rows, required this.state, this.windowDays});

  final List<Map<String, Object?>> rows;
  final AppState state;

  /// Set for the range "all": the card names the compared window.
  final int? windowDays;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('stats-period-vs-last'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardTitle(
              windowDays == null
                  ? i18n.tr('periodVsLast')
                  : i18n.tr('periodVsLastWindow', [windowDays!]),
              key: const ValueKey('stats-period-vs-last-title'),
            ),
            const SizedBox(height: 10),
            // No works in either window (e.g. "all" with nothing in the last
            // 60 days): a muted line instead of an empty card.
            if (rows.isEmpty)
              Text(
                i18n.tr('noStats'),
                key: const ValueKey('stats-period-vs-last-empty'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: GroupLabel(
                        state: state,
                        id: (row['group'] ?? uncategorisedGroupId).toString(),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Text(
                      i18n.formatDuration((row['seconds'] as num?)?.toInt() ?? 0),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 110,
                      child: Text(
                        () {
                          final delta = (row['delta_seconds'] as num?)?.toInt() ?? 0;
                          if (delta.abs() < 60) return i18n.tr('trendSame');
                          return i18n.tr(delta > 0 ? 'trendMore' : 'trendLess', [
                            i18n.formatDuration(delta.abs()),
                          ]);
                        }(),
                        textAlign: TextAlign.end,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: ((row['delta_seconds'] as num?)?.toInt() ?? 0) >= 60
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// "Group × agent": time and reported cost per group and agent.
class _GroupAgentCard extends StatelessWidget {
  const _GroupAgentCard({required this.rows, required this.state});

  final List<Map<String, Object?>> rows;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final head = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    );
    final cell = Theme.of(context).textTheme.bodySmall;
    return Card(
      key: const ValueKey('stats-group-agent'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardTitle(i18n.tr('groupAgentTable')),
            const SizedBox(height: 10),
            Table(
              columnWidths: const {
                0: FlexColumnWidth(3),
                1: FlexColumnWidth(3),
                2: FlexColumnWidth(2),
                3: FlexColumnWidth(2),
              },
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                TableRow(
                  children: [
                    Text(i18n.tr('colGroup'), style: head),
                    Text(i18n.tr('colAgent'), style: head),
                    Text(i18n.tr('colTime'), style: head, textAlign: TextAlign.end),
                    Text(i18n.tr('colCost'), style: head, textAlign: TextAlign.end),
                  ],
                ),
                for (final row in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: GroupLabel(
                          state: state,
                          id: (row['group'] ?? uncategorisedGroupId).toString(),
                          style: cell,
                        ),
                      ),
                      Text(
                        (row['agent'] ?? '').toString(),
                        overflow: TextOverflow.ellipsis,
                        style: cell,
                      ),
                      Text(
                        i18n.formatDuration((row['active_seconds'] as num?)?.toInt() ?? 0),
                        textAlign: TextAlign.end,
                        style: cell,
                      ),
                      Text(
                        row['cost_usd'] is num
                            ? '\$${(row['cost_usd'] as num).toStringAsFixed(2)}'
                            : '–',
                        textAlign: TextAlign.end,
                        style: cell,
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
