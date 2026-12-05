import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../widgets/work_card.dart';

/// Today page: live running works with 1 s clock + today's finished cards.
class TodayPage extends StatelessWidget {
  const TodayPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final live = state.liveWorks;
    final done = state.doneToday;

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
            for (final w in done)
              WorkCard(
                key: ValueKey('done-${w['id']}'),
                work: w,
                i18n: i18n,
              ),
          ],
        );

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: liveColumn),
                    const SizedBox(width: 16),
                    Expanded(child: doneColumn),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    liveColumn,
                    const SizedBox(height: 16),
                    doneColumn,
                  ],
                ),
        );
      },
    );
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
