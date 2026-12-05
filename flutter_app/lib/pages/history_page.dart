import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../widgets/work_card.dart';

/// History page: span/topic/agent filters, per-day 2-lane timeline bars,
/// Copy as text (Clipboard API), and Save as Markdown.
class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final days = state.historyDaysData;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 680;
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
                  SegmentedButton<int>(
                    segments: [
                      ButtonSegment(value: 7, label: Text(i18n.tr('days7'))),
                      ButtonSegment(value: 30, label: Text(i18n.tr('days30'))),
                      ButtonSegment(value: 90, label: Text(i18n.tr('days90'))),
                    ],
                    selected: {state.historyDays},
                    onSelectionChanged: (sel) =>
                        state.setHistoryFilters(days: sel.first),
                  ),
                  SizedBox(
                    width: 170,
                    child: DropdownButtonFormField<String?>(
                      isExpanded: true,
                      initialValue: state.knownTopics.contains(state.historyTopic)
                          ? state.historyTopic
                          : null,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: null,
                          child: Text(i18n.tr('allTopics'), overflow: TextOverflow.ellipsis),
                        ),
                        for (final t in state.knownTopics)
                          DropdownMenuItem(value: t, child: Text(t, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) => state.setHistoryFilters(
                        topic: v,
                        clearTopic: v == null,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 170,
                    child: DropdownButtonFormField<String?>(
                      isExpanded: true,
                      initialValue: state.knownAgents.contains(state.historyAgent)
                          ? state.historyAgent
                          : null,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: null,
                          child: Text(i18n.tr('allAgents'), overflow: TextOverflow.ellipsis),
                        ),
                        for (final a in state.knownAgents)
                          DropdownMenuItem(value: a, child: Text(a, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) => state.setHistoryFilters(
                        agent: v,
                        clearAgent: v == null,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: days.isEmpty
                        ? null
                        : () {
                            Clipboard.setData(
                              ClipboardData(text: state.buildHistoryPlainText()),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(i18n.tr('copied')),
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          },
                    icon: const Icon(Icons.copy, size: 16),
                    label: Text(i18n.tr('copyAsText')),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: state.exportHistoryMarkdown,
                    icon: const Icon(Icons.save_alt, size: 16),
                    label: Text(i18n.tr('save')),
                  ),
                ],
              ),
              if (state.exportMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  state.exportMessage!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: state.exportError ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (days.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      i18n.tr('noHistory'),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                for (final dayEntry in days) ...[
                  _DayHistorySection(
                    dayEntry: dayEntry,
                    nowMs: state.nowMs,
                    wide: wide,
                    state: state,
                  ),
                  const SizedBox(height: 16),
                ],
            ],
          ),
        );
      },
    );
  }
}

class _DayHistorySection extends StatelessWidget {
  const _DayHistorySection({
    required this.dayEntry,
    required this.nowMs,
    required this.wide,
    required this.state,
  });

  final Map<String, Object?> dayEntry;
  final int nowMs;
  final bool wide;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final day = (dayEntry['day'] ?? '').toString();
    final works = (dayEntry['works'] as List? ?? const []).cast<Map<String, Object?>>();
    final blocks = computeDayBlocks(works, day, nowMs, splitLanes: true);
    final totalSecs = works.fold<int>(
      0,
      (sum, w) => sum + ((w['active_seconds'] as num?)?.toInt() ?? 0),
    );
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              day,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            Text(
              state.i18n.formatDuration(totalSecs),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: (blocks.isNotEmpty && blocks.first.lanes > 1) ? 28 : 16,
          child: CustomPaint(
            painter: _TimelinePainter(
              blocks: blocks,
              trackColor: scheme.surfaceContainerHighest,
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (wide && works.length > 1)
          LayoutBuilder(
            builder: (context, box) {
              final cardWidth = (box.maxWidth - 10) / 2;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final w in works)
                    SizedBox(
                      width: cardWidth,
                      child: WorkCard(
                        key: ValueKey('hist-${w['id']}'),
                        work: w,
                        i18n: state.i18n,
                      ),
                    ),
                ],
              );
            },
          )
        else
          for (var i = 0; i < works.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            WorkCard(
              key: ValueKey('hist-${works[i]['id']}'),
              work: works[i],
              i18n: state.i18n,
            ),
          ],
      ],
    );
  }
}

class _TimelinePainter extends CustomPainter {
  const _TimelinePainter({required this.blocks, required this.trackColor});

  final List<DayTimelineBlock> blocks;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final trackPaint = Paint()..color = trackColor;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
      trackPaint,
    );
    for (final blk in blocks) {
      final laneH = size.height / blk.lanes;
      final top = blk.lane * laneH + 2;
      final h = (laneH - 4).clamp(4.0, size.height);
      final left = blk.from * size.width;
      final width = ((blk.to - blk.from) * size.width).clamp(4.0, size.width);
      final paint = Paint()..color = Color(blk.colorValue);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, width, h),
          const Radius.circular(4),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter oldDelegate) => true;
}
