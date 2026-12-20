import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../i18n.dart';
import '../services/sensitive_clipboard.dart';
import '../widgets/group_visuals.dart';
import '../widgets/topic_group_card.dart';
import '../widgets/work_card.dart';
import '../widgets/work_entry_dialogs.dart';

/// History page: span/topic/agent filters, per-day 2-lane timeline bars,
/// Copy as text (Clipboard API), and Save as Markdown.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.state});

  final AppState state;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  late final TextEditingController _search = TextEditingController(
    text: widget.state.historyQuery,
  );
  final FocusNode _searchFocus = FocusNode();
  final Map<String, GlobalKey<_DayHistorySectionState>> _sectionKeys =
      <String, GlobalKey<_DayHistorySectionState>>{};
  int _lastFocusTick = 0;

  void _focusWorkAcrossDays(String workId) {
    for (final entry in widget.state.historyDaysData) {
      final d = (entry['day'] ?? '').toString();
      final works = (entry['works'] as List? ?? const [])
          .cast<Map<String, Object?>>();
      if (works.any((w) => w['id']?.toString() == workId)) {
        _sectionKeys[d]?.currentState?.revealAndHighlight(workId);
        return;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _lastFocusTick = widget.state.historySearchFocusTick;
    if (_lastFocusTick > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant HistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state.historyQuery != _search.text) {
      _search.value = TextEditingValue(
        text: widget.state.historyQuery,
        selection: TextSelection.collapsed(offset: widget.state.historyQuery.length),
      );
    }
    if (widget.state.historySearchFocusTick != _lastFocusTick) {
      _lastFocusTick = widget.state.historySearchFocusTick;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _pickHistoryDay() async {
    final now = DateTime.now();
    DateTime initial = now;
    final current = widget.state.historyDay;
    if (current != null && current.length == 10) {
      final parsed = DateTime.tryParse(current);
      if (parsed != null && !parsed.isAfter(now)) {
        initial = parsed;
      }
    }
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year, now.month, now.day),
    );
    if (picked == null || !mounted) return;
    final formatted =
        '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}';
    widget.state.setHistoryFilters(day: formatted);
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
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
              TextField(
                key: const ValueKey('history-search'),
                controller: _search,
                focusNode: _searchFocus,
                maxLength: fieldCaps['query'],
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  hintText: i18n.tr('searchPlaceholder'),
                  border: const OutlineInputBorder(),
                  suffixIcon: state.historyQuery.isEmpty
                      ? null
                      : IconButton(
                          key: const ValueKey('history-search-clear'),
                          tooltip: i18n.tr('searchClear'),
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () {
                            _search.clear();
                            state.setHistoryFilters(clearQuery: true);
                          },
                        ),
                ),
                onChanged: (v) => state.setHistoryFilters(query: v),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<int>(
                    emptySelectionAllowed: true,
                    segments: [
                      ButtonSegment(value: 7, label: Text(i18n.tr('days7'))),
                      ButtonSegment(value: 30, label: Text(i18n.tr('days30'))),
                      ButtonSegment(value: 90, label: Text(i18n.tr('days90'))),
                    ],
                    selected: state.historyDay == null
                        ? {state.historyDays}
                        : <int>{},
                    onSelectionChanged: (sel) {
                      if (sel.isEmpty) return;
                      state.setHistoryFilters(days: sel.first, clearDay: true);
                    },
                  ),
                  if (state.historyDay == null)
                    OutlinedButton.icon(
                      key: const ValueKey('history-day-picker'),
                      onPressed: _pickHistoryDay,
                      icon: const Icon(Icons.calendar_today, size: 15),
                      label: Text(i18n.tr('historyPickDay')),
                    )
                  else
                    InputChip(
                      key: const ValueKey('history-day-chip'),
                      avatar: const Icon(Icons.calendar_today, size: 15),
                      label: Text(state.historyDay!),
                      deleteIcon: const Icon(
                        Icons.close,
                        key: ValueKey('history-day-clear'),
                        size: 16,
                      ),
                      deleteButtonTooltipMessage: i18n.tr('historyClearDay'),
                      onPressed: _pickHistoryDay,
                      onDeleted: () => state.setHistoryFilters(clearDay: true),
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
                  SizedBox(
                    key: const ValueKey('history-group-filter'),
                    width: 190,
                    child: DropdownButtonFormField<String?>(
                      key: ValueKey(
                        'hgf-${state.historyGroup}-${state.topicGroups.ids.join(',')}',
                      ),
                      isExpanded: true,
                      initialValue: state.historyGroup,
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
                      onChanged: (v) => state.setHistoryFilters(
                        group: v,
                        clearGroup: v == null,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: state.historyTruncated
                        ? i18n.tr('copyTextShownTip', [state.historyShownCount])
                        : i18n.tr('copyTextTip'),
                    child: OutlinedButton.icon(
                      onPressed: days.isEmpty
                          ? null
                          : () async {
                              final messenger = ScaffoldMessenger.of(context);
                              final ok = await copySensitiveText(
                                state.buildHistoryPlainText(),
                              );
                              if (!mounted) return;
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    i18n.tr(ok ? 'copied' : 'copyFailed'),
                                  ),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            },
                      icon: const Icon(Icons.copy, size: 16),
                      label: Text(i18n.tr('copyAsText')),
                    ),
                  ),
                  Tooltip(
                    message: i18n.tr('saveMarkdownTip'),
                    child: FilledButton.tonalIcon(
                      onPressed: state.exportHistoryMarkdown,
                      icon: const Icon(Icons.save_alt, size: 16),
                      label: Text(i18n.tr('save')),
                    ),
                  ),
                  if (state.isDeveloperMode)
                    Tooltip(
                      message: i18n.tr('saveCsvTip'),
                      child: OutlinedButton.icon(
                        key: const ValueKey('history-save-csv'),
                        onPressed: state.exportHistoryCsv,
                        icon: const Icon(Icons.table_chart_outlined, size: 16),
                        label: Text(i18n.tr('saveCsv')),
                      ),
                    ),
                ],
              ),
              if (state.historyTruncated) ...[
                const SizedBox(height: 10),
                Card(
                  key: const ValueKey('history-truncated-banner'),
                  color: scheme.secondaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 16,
                          color: scheme.onSecondaryContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            i18n.tr('historyTruncatedCount', [
                              state.historyShownCount,
                              state.historyTotalCount,
                            ]),
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSecondaryContainer,
                            ),
                          ),
                        ),
                        if (state.historyHasMore)
                          TextButton(
                            key: const ValueKey('history-load-more-top'),
                            onPressed: state.loadMoreHistory,
                            child: Text(i18n.tr('historyLoadMore')),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
              if (state.uncategorisedTopics.isNotEmpty && !state.sortOpen) ...[
                const SizedBox(height: 10),
                _UncategorisedBanner(state: state),
              ],
              if (state.sortOpen) ...[
                const SizedBox(height: 10),
                _SortList(state: state),
              ],
              if (state.historyMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  state.historyMessage!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: state.groupError ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ],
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
                  Builder(
                    builder: (context) {
                      final dayKeyStr = (dayEntry['day'] ?? '').toString();
                      final secKey = _sectionKeys.putIfAbsent(
                        dayKeyStr,
                        GlobalKey<_DayHistorySectionState>.new,
                      );
                      return _DayHistorySection(
                        key: secKey,
                        dayEntry: dayEntry,
                        nowMs: state.nowMs,
                        wide: wide,
                        state: state,
                        onJumpToWork: _focusWorkAcrossDays,
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                if (state.historyHasMore)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: OutlinedButton.icon(
                        key: const ValueKey('history-load-more'),
                        onPressed: state.loadMoreHistory,
                        icon: const Icon(Icons.expand_more, size: 18),
                        label: Text(
                          i18n.tr('historyLoadMoreCount', [
                            (state.historyTotalCount - state.historyShownCount)
                                .clamp(0, 999999),
                          ]),
                        ),
                      ),
                    ),
                  )
                else if (state.historyTruncated)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      i18n.tr('historyTruncatedCount', [
                        state.historyShownCount,
                        state.historyTotalCount,
                      ]),
                      key: const ValueKey('history-cap-reached'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
            ],
          ),
        );
      },
    );
  }
}

class _DayHistorySection extends StatefulWidget {
  const _DayHistorySection({
    super.key,
    required this.dayEntry,
    required this.nowMs,
    required this.wide,
    required this.state,
    this.onJumpToWork,
  });

  final Map<String, Object?> dayEntry;
  final int nowMs;
  final bool wide;
  final AppState state;
  final void Function(String workId)? onJumpToWork;

  @override
  State<_DayHistorySection> createState() => _DayHistorySectionState();
}

class _DayHistorySectionState extends State<_DayHistorySection> {
  final Set<String> _open = <String>{};
  final Map<String, GlobalKey> _cardKeys = <String, GlobalKey>{};
  String? _highlightedWorkId;

  String _formatClock(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  String _blockTooltip(DayTimelineBlock blk, AiMonitorI18n i18n) {
    final w = blk.work;
    final title = (w['title'] ?? '').toString().trim();
    final agent = (w['agent'] ?? '').toString().trim();
    final status = (w['status'] ?? '').toString();
    final secs = (w['active_seconds'] as num?)?.toInt() ?? 0;
    final startStr = blk.fromMs > 0 ? _formatClock(blk.fromMs) : '';
    final endStr = blk.toMs > 0 ? _formatClock(blk.toMs) : '';
    final spanText = startStr.isEmpty
        ? ''
        : status == 'active'
            ? '$startStr–…'
            : status == 'paused'
                ? '$startStr–$endStr (${i18n.tr('stPaused').toLowerCase()})'
                : '$startStr–$endStr';
    final parts = <String>[
      if (title.isNotEmpty) title,
      if (agent.isNotEmpty) agent,
      if (spanText.isNotEmpty) spanText,
      i18n.formatDuration(secs),
    ];
    return parts.join(' · ');
  }

  /// Expand any enclosing cluster and scroll to [workId] in this day section.
  void revealAndHighlight(String workId) {
    final day = (widget.dayEntry['day'] ?? '').toString();
    final works = (widget.dayEntry['works'] as List? ?? const [])
        .cast<Map<String, Object?>>();
    final clusters = groupWorksByTopicCluster(works);
    setState(() {
      _highlightedWorkId = workId;
      for (final c in clusters) {
        if (c.totalWorks > 1 &&
            c.works.any((item) => item['id']?.toString() == workId)) {
          _open.add('$day::${c.id}');
          break;
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _cardKeys[workId]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 220),
          alignment: 0.2,
        );
      }
    });
  }

  void _focusWork(
    Map<String, Object?> work,
    String day,
    List<TopicWorkCluster> clusters,
    List<Map<String, Object?>> dayWorks,
  ) {
    final workId = work['id']?.toString();
    if (workId == null || workId.isEmpty) return;
    if (dayWorks.any((w) => w['id']?.toString() == workId)) {
      revealAndHighlight(workId);
    } else {
      widget.onJumpToWork?.call(workId);
    }
  }

  List<double> _localTickFractions(String day) {
    final parts = day.split('-');
    if (parts.length != 3) return const [0.25, 0.5, 0.75];
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return const [0.25, 0.5, 0.75];
    final start = DateTime(y, m, d).millisecondsSinceEpoch;
    final end = DateTime(y, m, d + 1).millisecondsSinceEpoch;
    final span = end - start;
    if (span <= 0) return const [0.25, 0.5, 0.75];
    return [
      for (final hour in const [6, 12, 18])
        ((DateTime(y, m, d, hour).millisecondsSinceEpoch - start) / span)
            .clamp(0.0, 1.0),
    ];
  }

  Rect _blockRect(DayTimelineBlock blk, double totalW, double timelineHeight) {
    final laneH = timelineHeight / blk.lanes;
    final top = blk.lane * laneH + 1;
    final h = (laneH - 2).clamp(6.0, timelineHeight);
    final rawW = (blk.to - blk.from) * totalW;
    final w = math.max(8.0, rawW).clamp(0.0, totalW).toDouble();
    final rawLeft = blk.from * totalW;
    final left = rawLeft.clamp(0.0, math.max(0.0, totalW - w)).toDouble();
    return Rect.fromLTWH(left, top, w, h);
  }

  Future<void> _handleBlockTap(
    DayTimelineBlock tapped,
    List<DayTimelineBlock> blocks,
    double totalW,
    double timelineHeight,
    String day,
    List<TopicWorkCluster> clusters,
    List<Map<String, Object?>> dayWorks,
    AiMonitorI18n i18n,
  ) async {
    final tappedRect = _blockRect(tapped, totalW, timelineHeight);
    final overlapping = blocks
        .where((b) => _blockRect(b, totalW, timelineHeight).overlaps(tappedRect))
        .toList();
    if (overlapping.length <= 1) {
      _focusWork(tapped.work, day, clusters, dayWorks);
      return;
    }
    final picked = await showDialog<DayTimelineBlock>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('timeline-overlap-chooser'),
        title: Text(i18n.tr('taskSpansLabel')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final blk in overlapping)
                  ListTile(
                    dense: true,
                    key: ValueKey('timeline-choice-${blk.work['id']}'),
                    leading: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: Color(blk.colorValue),
                        shape: BoxShape.circle,
                      ),
                    ),
                    title: Text(
                      (blk.work['title'] ?? '').toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      _blockTooltip(blk, i18n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.of(ctx).pop(blk),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(i18n.tr('closeCard')),
          ),
        ],
      ),
    );
    if (picked != null && mounted) {
      _focusWork(picked.work, day, clusters, dayWorks);
    }
  }

  Widget _card(Map<String, Object?> w) {
    final state = widget.state;
    final groupId = groupIdOf(w);
    final rawTopic = (w['topic'] ?? '').toString();
    final topic = rawTopic.isEmpty ? defaultTopic : rawTopic;
    final id = (w['id'] ?? '').toString();
    final highlighted = id.isNotEmpty && id == _highlightedWorkId;
    final scheme = Theme.of(context).colorScheme;
    final card = WorkCard(
      key: ValueKey('hist-${w['id']}'),
      work: w,
      i18n: state.i18n,
      developerMode: state.isDeveloperMode,
      groupColor: Color(state.groupColorValue(groupId)),
      groupName: state.groupName(groupId),
      groupChoices: [
        for (final gid in state.topicGroups.ids)
          (gid, GroupLabel(state: state, id: gid)),
      ],
      onPutIntoGroup: (gid) => state.pinTopicToGroup(topic, gid),
      onEdit: () => openEditWorkDialog(context, state, w),
      onDelete: () => openDeleteWorkDialog(context, state, w),
    );
    if (id.isEmpty) return card;
    final key = _cardKeys.putIfAbsent(id, GlobalKey.new);
    return Container(
      key: key,
      decoration: highlighted
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: scheme.primary, width: 2),
            )
          : null,
      child: card,
    );
  }

  Widget _singletonRun(List<Map<String, Object?>> run) {
    if (widget.wide && run.length > 1) {
      return LayoutBuilder(
        builder: (context, box) {
          final cardWidth = ((box.maxWidth - 10) / 2).clamp(200.0, double.infinity);
          return Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final w in run)
                SizedBox(
                  width: cardWidth,
                  child: _card(w),
                ),
            ],
          );
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < run.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _card(run[i]),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final i18n = state.i18n;
    final day = (widget.dayEntry['day'] ?? '').toString();
    final works = (widget.dayEntry['works'] as List? ?? const []).cast<Map<String, Object?>>();
    final timelineWorks = (widget.dayEntry['timeline_works'] as List? ??
            widget.dayEntry['works'] as List? ??
            const [])
        .cast<Map<String, Object?>>();
    final blocks = computeDayBlocks(timelineWorks, day, widget.nowMs, splitLanes: true);
    final extraOverlaps = blocks.where((b) => b.overflowed).length;
    final totalSecs = works.fold<int>(
      0,
      (sum, w) => sum + ((w['active_seconds'] as num?)?.toInt() ?? 0),
    );
    final clusters = groupWorksByTopicCluster(works);
    final scheme = Theme.of(context).colorScheme;
    final timelineHeight =
        (blocks.isNotEmpty && blocks.first.lanes > 1) ? 30.0 : 18.0;

    // Build chronological segments: full-width TopicGroupCards for multi-task
    // clusters, and grouped runs of consecutive singletons for 2-column Wrap.
    final segments = <Widget>[];
    final pendingSingletons = <Map<String, Object?>>[];
    void flushSingletons() {
      if (pendingSingletons.isEmpty) return;
      segments.add(_singletonRun(List<Map<String, Object?>>.from(pendingSingletons)));
      pendingSingletons.clear();
    }

    for (final c in clusters) {
      if (c.totalWorks == 1) {
        pendingSingletons.add(c.works.first);
      } else {
        flushSingletons();
        final openKey = '$day::${c.id}';
        segments.add(
          TopicGroupCard(
            key: ValueKey('hist-cluster-$openKey'),
            cluster: c,
            expanded: _open.contains(openKey),
            onToggle: () => setState(() {
              if (!_open.add(openKey)) _open.remove(openKey);
            }),
            groupColor: Color(state.groupColorValue(c.group)),
            i18n: i18n,
            twoColumns: widget.wide,
            itemBuilder: _card,
          ),
        );
      }
    }
    flushSingletons();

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
              i18n.formatDuration(totalSecs),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Flexible(
              child: Tooltip(
                message: i18n.tr('taskSpansHint'),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        i18n.tr('taskSpansLabel'),
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.info_outline,
                      size: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
            if (extraOverlaps > 0) ...[
              const SizedBox(width: 8),
              Container(
                key: ValueKey('timeline-overlap-$day'),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  i18n.trn('timelineOverlapN', extraOverlaps),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontSize: 10,
                    color: scheme.onTertiaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: timelineHeight,
          child: LayoutBuilder(
            builder: (context, box) {
              final totalW = box.maxWidth;
              final tickFractions = _localTickFractions(day);
              return Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _TimelinePainter(
                        blocks: blocks,
                        trackColor: scheme.surfaceContainerHighest,
                        tickColor: scheme.outlineVariant.withValues(alpha: 0.45),
                        highlightColor: scheme.primary,
                        highlightedWorkId: _highlightedWorkId,
                        tickFractions: tickFractions,
                      ),
                    ),
                  ),
                  if (totalW > 0)
                    for (final blk in blocks)
                      Builder(
                        builder: (context) {
                          final rect = _blockRect(blk, totalW, timelineHeight);
                          final workId = (blk.work['id'] ?? '').toString();
                          return Positioned(
                            left: rect.left,
                            top: rect.top,
                            width: rect.width,
                            height: rect.height,
                            child: Tooltip(
                              message: _blockTooltip(blk, i18n),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  key: ValueKey('timeline-block-$day-$workId'),
                                  borderRadius: BorderRadius.circular(4),
                                  onTap: () => _handleBlockTap(
                                    blk,
                                    blocks,
                                    totalW,
                                    timelineHeight,
                                    day,
                                    clusters,
                                    works,
                                    i18n,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 2),
        Row(
          key: ValueKey('timeline-axis-$day'),
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final tick in const ['00:00', '06:00', '12:00', '18:00', '24:00'])
              Text(
                tick,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontSize: 10,
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < segments.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          segments[i],
        ],
      ],
    );
  }
}

class _UncategorisedBanner extends StatelessWidget {
  const _UncategorisedBanner({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final n = state.uncategorisedTopics.length;
    return Card(
      key: const ValueKey('history-uncat-banner'),
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(
              groupIconData(state.groupIconName(uncategorisedGroupId)),
              size: 16,
              color: Color(state.groupColorValue(uncategorisedGroupId)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                i18n.trn('uncatTopicsN', n),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            TextButton(
              key: const ValueKey('history-sort-now'),
              onPressed: state.openSort,
              child: Text(i18n.tr('sortNow')),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Sort now": the uncategorised topics of the span with a group picker each.
// TODO(task 07 step 6): "Suggest with AI" button here — send only topic strings
// and group names to the shared AI helper (~/.config/maprisma-ai/settings.json),
// then let the user accept or reject each suggestion (accepted = pinned topic).
class _SortList extends StatelessWidget {
  const _SortList({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final rows = state.uncategorisedTopics;
    return Card(
      key: const ValueKey('history-sort-list'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    i18n.tr('sortTitle'),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('history-sort-close'),
                  onPressed: state.closeSort,
                  child: Text(i18n.tr('sortClose')),
                ),
              ],
            ),
            Text(
              i18n.tr('sortHint'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (rows.isEmpty)
              Text(i18n.tr('sortEmpty'), style: Theme.of(context).textTheme.bodySmall)
            else
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              (row['key'] ?? defaultTopic).toString(),
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            Text(
                              '${i18n.trn('worksN', (row['works'] as num?)?.toInt() ?? 0)} · '
                              '${i18n.formatDuration((row['active_seconds'] as num?)?.toInt() ?? 0)}',
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Bounded, so a 40-character group name cannot push the
                      // row past a narrow window (round 2, finding c).
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 170),
                        child: DropdownButtonHideUnderline(
                        child: DropdownButton<String?>(
                          key: ValueKey('sort-pick-${row['topic_key']}'),
                          hint: Text(
                            i18n.tr('groupPicker'),
                            overflow: TextOverflow.ellipsis,
                          ),
                          value: null,
                          isDense: true,
                          isExpanded: true,
                          items: groupMenuItems(state, withUncategorised: false),
                          onChanged: (id) {
                            if (id != null) {
                              state.pinTopicToGroup((row['key'] ?? '').toString(), id);
                            }
                          },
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

class _TimelinePainter extends CustomPainter {
  const _TimelinePainter({
    required this.blocks,
    required this.trackColor,
    required this.tickColor,
    required this.highlightColor,
    this.highlightedWorkId,
    this.tickFractions = const [0.25, 0.5, 0.75],
  });

  final List<DayTimelineBlock> blocks;
  final Color trackColor;
  final Color tickColor;
  final Color highlightColor;
  final String? highlightedWorkId;
  final List<double> tickFractions;

  @override
  void paint(Canvas canvas, Size size) {
    final trackPaint = Paint()..color = trackColor;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
      trackPaint,
    );
    final tickPaint = Paint()
      ..color = tickColor
      ..strokeWidth = 1;
    for (final frac in tickFractions) {
      final x = size.width * frac;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), tickPaint);
    }
    for (final blk in blocks) {
      final laneH = size.height / blk.lanes;
      final top = blk.lane * laneH + 2;
      final h = (laneH - 4).clamp(4.0, size.height);
      final left = blk.from * size.width;
      final width = ((blk.to - blk.from) * size.width).clamp(4.0, size.width);
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, width, h),
        const Radius.circular(4),
      );
      final isPaused = blk.work['status'] == 'paused';
      final baseColor = Color(blk.colorValue);
      final paint = Paint()
        ..color = isPaused ? baseColor.withValues(alpha: 0.45) : baseColor;
      canvas.drawRRect(rrect, paint);
      if (isPaused) {
        final pausedBorder = Paint()
          ..color = baseColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
        canvas.drawRRect(rrect, pausedBorder);
      }
      final workId = blk.work['id']?.toString();
      if (highlightedWorkId != null &&
          workId != null &&
          workId == highlightedWorkId) {
        final selBorder = Paint()
          ..color = highlightColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2;
        canvas.drawRRect(rrect, selBorder);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter oldDelegate) => true;
}
