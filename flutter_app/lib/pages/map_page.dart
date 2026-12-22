import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../theme.dart';

/// Interactive radial Agent Map + agent detail, payment type, and setup guide card.
class MapPage extends StatelessWidget {
  const MapPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final selected = state.agentById(state.selectedAgentId);
    final showBanner = state.mapMessage != null || state.undoAvailable;
    final hasLive = state.isReceivingData;

    Widget buildActiveBanner() => _ActiveNowBanner(state: state);

    Widget buildBanner() => _StatusBanner(
      message: state.mapMessage ?? '',
      isError: state.mapMessageError,
      warning: state.mapWarning,
      showUndo: state.undoAvailable,
      undoLabel: state.undoTargetLabel != null
          ? i18n.tr('undoNamed', [state.undoTargetLabel!])
          : i18n.tr('undo'),
      onUndo: state.undoLast,
    );

    final detailWidget = selected != null
        ? _AgentDetailCard(state: state, agent: selected)
        : _MapHintCard(state: state);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 680 && constraints.hasBoundedHeight;
        if (wide) {
          final rowW = math.min(constraints.maxWidth - 32, 1280.0);
          final rightW = (rowW * 0.42).clamp(320.0, 520.0);
          final leftW = rowW - 12 - rightW;
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (hasLive) ...[
                  SizedBox(width: rowW, child: buildActiveBanner()),
                  const SizedBox(height: 12),
                ],
                if (showBanner) ...[
                  SizedBox(width: rowW, child: buildBanner()),
                  const SizedBox(height: 12),
                ],
                Expanded(
                  child: Center(
                    child: SizedBox(
                      width: rowW,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: leftW,
                            child: _MapCanvasCard(state: state, fit: false),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: rightW,
                            child: SingleChildScrollView(child: detailWidget),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasLive) ...[
                buildActiveBanner(),
                const SizedBox(height: 12),
              ],
              if (showBanner) ...[
                buildBanner(),
                const SizedBox(height: 12),
              ],
              _MapCanvasCard(state: state, fit: true),
              const SizedBox(height: 12),
              detailWidget,
            ],
          ),
        );
      },
    );
  }
}

class _ActiveNowBanner extends StatelessWidget {
  const _ActiveNowBanner({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final runningGreen = markColorsOf(context).running;
    final live = state.recentlyReceivedWorks;
    final shown = live.take(3).toList();
    final extra = live.length - shown.length;

    return Card(
      key: const ValueKey('map-active-banner'),
      color: runningGreen.withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: runningGreen.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: runningGreen,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${i18n.tr('mapReceivingData')} (${live.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: runningGreen,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  key: const ValueKey('map-active-open-today'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => state.setTab(MonitorTab.today),
                  child: Text(i18n.tr('mapActiveOpenToday')),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final w in shown)
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  final key = agentKey(w['agent']);
                  if (key != null && state.agentById(key) != null) {
                    state.selectAgent(key);
                  } else {
                    state.setTab(MonitorTab.today);
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
                  child: Row(
                    children: [
                      Container(
                        constraints: const BoxConstraints(maxWidth: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: Color(agentColorValue(w['agent'])).withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(agentColorValue(w['agent'])),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                (w['agent'] ?? w['client'] ?? '').toString(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          (w['title'] ?? '').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      if (w['status'] == 'paused') ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            i18n.tr('paused'),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      ],
                      const SizedBox(width: 8),
                      Text(
                        (w['status'] == 'active' || w['status'] == 'paused')
                            ? formatClock(
                                liveWorkSeconds(w, state.snapshotAtMs, state.nowMs),
                              )
                            : state.formatAgeShort(
                                w['updated_at'] ?? w['ended_at'] ?? w['started_at'],
                              ),
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (extra > 0)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 2),
                child: Text(
                  '+$extra',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.isError,
    required this.warning,
    required this.showUndo,
    required this.undoLabel,
    required this.onUndo,
  });

  final String message;
  final bool isError;
  final String? warning;
  final bool showUndo;
  final String undoLabel;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = isError ? scheme.errorContainer : scheme.surfaceContainerHigh;
    final fg = isError ? scheme.onErrorContainer : scheme.onSurface;
    return Card(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    message,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: fg),
                  ),
                ),
                if (showUndo) ...[
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: onUndo,
                    icon: const Icon(Icons.undo, size: 16),
                    label: Text(undoLabel),
                  ),
                ],
              ],
            ),
            if (warning != null && warning!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                warning!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: markColorsOf(context).warn,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MapCanvasCard extends StatefulWidget {
  const _MapCanvasCard({required this.state, required this.fit});

  final AppState state;
  final bool fit;

  @override
  State<_MapCanvasCard> createState() => _MapCanvasCardState();
}

class _MapCanvasCardState extends State<_MapCanvasCard> {
  String? _draggingId;
  Offset? _dragPos;

  double _measureLabelHeight(BuildContext context) {
    final tp = TextPainter(
      text: TextSpan(
        text: 'Ag',
        style: Theme.of(context).textTheme.labelSmall,
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final h = 3.0 + tp.height;
    tp.dispose();
    return h;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final runningGreen = markColorsOf(context).running;
    final i18n = widget.state.i18n;
    final labelH = _measureLabelHeight(context);

    final canvasArea = LayoutBuilder(
      builder: (context, box) {
        final geom = computeMapGeometry(
          box.maxWidth,
          widget.fit ? 0 : box.maxHeight,
          labelH: labelH,
          fit: widget.fit,
        );
        final stack = _buildCanvasStack(
          context,
          boxWidth: box.maxWidth,
          geom: geom,
          labelH: labelH,
          runningGreen: runningGreen,
        );
        return widget.fit ? SizedBox(height: geom.height, child: stack) : stack;
      },
    );

    final hint = Text(
      i18n.tr('mapHint'),
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    );

    return Card(
      child: Padding(
        padding: widget.fit
            ? const EdgeInsets.fromLTRB(8, 4, 8, 12)
            : const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: widget.fit ? MainAxisSize.min : MainAxisSize.max,
          children: [
            if (widget.fit) canvasArea else Expanded(child: canvasArea),
            const SizedBox(height: 8),
            hint,
          ],
        ),
      ),
    );
  }

  Widget _buildCanvasStack(
    BuildContext context, {
    required double boxWidth,
    required MapGeometry geom,
    required double labelH,
    required Color runningGreen,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final agents = widget.state.agents;
    final i18n = widget.state.i18n;
    final positions = ringPoints(
      agents.length,
      geom.cx,
      geom.cy,
      geom.ringR,
    );

    final lines = <_MapEdge>[];
    for (var i = 0; i < agents.length; i++) {
      final a = agents[i];
      final id = a['id'] as String;
      final connected = a['connected'] == true;
      final pos = (_draggingId == id && _dragPos != null)
          ? _dragPos!
          : Offset(positions[i].x, positions[i].y);
      final isReceiving = widget.state.isAgentReceivingNow(id);
      final hasData = widget.state.hasAgentReportedData(id);
      lines.add(
        _MapEdge(
          pos: pos,
          connected: connected,
          active: isReceiving,
          hasData: hasData,
          color: Color(agentColorValue(id)),
        ),
      );
    }

    return Stack(
      key: const ValueKey('map-canvas'),
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _MapLinesPainter(
              center: Offset(geom.cx, geom.cy),
              ringRadius: geom.ringR,
              edges: lines,
              ringColor: scheme.outlineVariant,
              activeColor: runningGreen,
            ),
          ),
        ),
        // Center Hub
        Positioned(
          key: const ValueKey('map-hub'),
          left: geom.cx - geom.hubR,
          top: geom.cy - geom.hubR,
          width: geom.hubR * 2,
          height: geom.hubR * 2,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.surfaceContainerHighest,
              border: Border.all(
                color: widget.state.isReceivingData
                    ? runningGreen
                    : scheme.primary,
                width: 2.5,
              ),
            ),
            padding: const EdgeInsets.all(6),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    i18n.tr('mapHubTitle'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    i18n.tr('mapConnectedCount', [widget.state.connectedCount]),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (widget.state.isReceivingData) ...[
                    const SizedBox(height: 2),
                    Text(
                      i18n.tr('mapReceivingCount', [widget.state.receivingAgentsCount]),
                      key: const ValueKey('map-hub-active'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: runningGreen,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ] else if (widget.state.reportingAgentsCount > 0) ...[
                    const SizedBox(height: 2),
                    Text(
                      i18n.tr('mapReportingCount', [widget.state.reportingAgentsCount]),
                      key: const ValueKey('map-hub-reporting'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        // Agent Nodes (circle + independent clamped label)
        for (var i = 0; i < agents.length; i++)
          ..._buildAgentNodeParts(
            context,
            agent: agents[i],
            basePos: Offset(positions[i].x, positions[i].y),
            boxWidth: boxWidth,
            geom: geom,
            labelH: labelH,
            runningGreen: runningGreen,
          ),
      ],
    );
  }

  List<Widget> _buildAgentNodeParts(
    BuildContext context, {
    required Map<String, Object?> agent,
    required Offset basePos,
    required double boxWidth,
    required MapGeometry geom,
    required double labelH,
    required Color runningGreen,
  }) {
    final id = agent['id'] as String;
    final label = (agent['label'] ?? id).toString();
    final installed = agent['installed'] == true;
    final connected = agent['connected'] == true;
    final isAuto = agent['mode'] == 'auto';
    final selected = widget.state.selectedAgentId == id;
    final live = worksOfAgent(widget.state.liveWorks, id);
    final active = widget.state.isAgentReceivingNow(id);
    final hasData = widget.state.hasAgentReportedData(id);
    final activity = widget.state.agentActivity[id];
    final color = Color(agentColorValue(id));
    final scheme = Theme.of(context).colorScheme;

    final isDragging = _draggingId == id && _dragPos != null;
    final pos = isDragging ? _dragPos! : basePos;
    final half = geom.nodeD / 2;
    final animDuration =
        isDragging ? Duration.zero : const Duration(milliseconds: 180);

    final tooltipMsg = live.isNotEmpty
        ? '$label — ${live.first['title'] ?? ''}'
        : (activity != null && activity.works > 0
              ? '$label — ${widget.state.i18n.tr('agentLastData', [widget.state.formatAgeShort(activity.lastAt), widget.state.i18n.trn('worksN', activity.works)])}'
              : label);

    final labelLeft = (pos.dx - geom.labelW / 2)
        .clamp(0.0, math.max(0.0, boxWidth - geom.labelW))
        .toDouble();

    final circle = AnimatedPositioned(
      duration: animDuration,
      curve: Curves.easeOutCubic,
      left: pos.dx - half,
      top: pos.dy - half,
      width: geom.nodeD,
      height: geom.nodeD,
      child: GestureDetector(
        key: ValueKey('map-node-$id'),
        onTap: () => widget.state.selectAgent(id),
        onPanStart: installed
            ? (_) => setState(() {
                _draggingId = id;
                _dragPos = basePos;
              })
            : null,
        onPanUpdate: installed
            ? (details) => setState(() {
                final cur = _dragPos ?? basePos;
                final next = cur + details.delta;
                final minX = half;
                final maxX = math.max(minX, boxWidth - half);
                final minY = half;
                final maxY = math.max(minY, geom.height - half - labelH);
                _dragPos = Offset(
                  next.dx.clamp(minX, maxX),
                  next.dy.clamp(minY, maxY),
                );
              })
            : null,
        onPanEnd: installed
            ? (_) {
                final drop = _dragPos ?? basePos;
                final action = computeDropAction(
                  dropX: drop.dx,
                  dropY: drop.dy,
                  hubX: geom.cx,
                  hubY: geom.cy,
                  hubRadius: geom.hubR,
                  ringRadius: geom.ringR,
                  connected: connected,
                  reach: geom.reach,
                );
                setState(() {
                  _draggingId = null;
                  _dragPos = null;
                });
                widget.state.selectAgent(id);
                if (!isAuto) return;
                if (action == 'connect') {
                  widget.state.connect(id);
                } else if (action == 'disconnect') {
                  widget.state.disconnect(id);
                }
              }
            : null,
        child: Tooltip(
          message: tooltipMsg,
          child: Opacity(
            opacity: installed ? 1.0 : 0.45,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: geom.nodeD,
                  height: geom.nodeD,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: connected
                        ? color.withValues(alpha: 0.25)
                        : scheme.surfaceContainerHigh,
                    border: Border.all(
                      color: active
                          ? runningGreen
                          : (selected ? scheme.primary : color),
                      width: (active || selected) ? 3.0 : 1.8,
                    ),
                    boxShadow: active
                        ? [
                            BoxShadow(
                              color: runningGreen.withValues(alpha: 0.45),
                              blurRadius: 12,
                              spreadRadius: 2,
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    agentInitials(id, label),
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                if (active)
                  Positioned(
                    key: ValueKey('map-node-active-dot-$id'),
                    top: -2,
                    right: -2,
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: runningGreen,
                        border: Border.all(color: scheme.surface, width: 2),
                      ),
                    ),
                  )
                else if (hasData)
                  Positioned(
                    key: ValueKey('map-node-data-dot-$id'),
                    bottom: -1,
                    right: -1,
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: color,
                        border: Border.all(color: scheme.surface, width: 1.5),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final labelWidget = AnimatedPositioned(
      duration: animDuration,
      curve: Curves.easeOutCubic,
      left: labelLeft,
      top: pos.dy + half + 3,
      width: geom.labelW,
      child: IgnorePointer(
        child: Opacity(
          opacity: installed ? 1.0 : 0.45,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: active ? runningGreen : scheme.onSurface,
              fontWeight: active ? FontWeight.w700 : null,
            ),
          ),
        ),
      ),
    );

    return [circle, labelWidget];
  }
}

final class _MapEdge {
  const _MapEdge({
    required this.pos,
    required this.connected,
    required this.active,
    required this.hasData,
    required this.color,
  });

  final Offset pos;
  final bool connected;
  final bool active;
  final bool hasData;
  final Color color;
}

class _MapLinesPainter extends CustomPainter {
  const _MapLinesPainter({
    required this.center,
    required this.ringRadius,
    required this.edges,
    required this.ringColor,
    required this.activeColor,
  });

  final Offset center;
  final double ringRadius;
  final List<_MapEdge> edges;
  final Color ringColor;
  final Color activeColor;

  void _drawDashedLine(Canvas canvas, Offset start, Offset end, Paint paint) {
    final diff = end - start;
    final dist = diff.distance;
    if (dist <= 0) return;
    final dir = diff / dist;
    const dashLen = 5.0;
    const gapLen = 4.0;
    var walked = 0.0;
    while (walked < dist) {
      final segEnd = math.min(walked + dashLen, dist);
      canvas.drawLine(start + dir * walked, start + dir * segEnd, paint);
      walked += dashLen + gapLen;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final ringPaint = Paint()
      ..color = ringColor.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawCircle(center, ringRadius, ringPaint);

    for (final edge in edges) {
      if (!edge.connected) continue;
      if (edge.active) {
        final paint = Paint()
          ..color = activeColor
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(center, edge.pos, paint);
      } else if (edge.hasData) {
        final paint = Paint()
          ..color = edge.color.withValues(alpha: 0.75)
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(center, edge.pos, paint);
      } else {
        final paint = Paint()
          ..color = edge.color.withValues(alpha: 0.38)
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round;
        _drawDashedLine(canvas, center, edge.pos, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MapLinesPainter oldDelegate) => true;
}

class _MapHintCard extends StatelessWidget {
  const _MapHintCard({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr('mapNoSelection'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              i18n.tr('billingDisclaimer'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AgentDetailCard extends StatefulWidget {
  const _AgentDetailCard({required this.state, required this.agent});

  final AppState state;
  final Map<String, Object?> agent;

  @override
  State<_AgentDetailCard> createState() => _AgentDetailCardState();
}

class _AgentDetailCardState extends State<_AgentDetailCard> {
  String? _billingType;
  late final TextEditingController _planCtrl;
  String? _loadedForAgent;

  @override
  void initState() {
    super.initState();
    _planCtrl = TextEditingController();
    _syncFromState();
  }

  @override
  void didUpdateWidget(covariant _AgentDetailCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.agent['id'] != _loadedForAgent) {
      _syncFromState();
    }
  }

  void _syncFromState() {
    final id = widget.agent['id'] as String;
    _loadedForAgent = id;
    final cur = widget.state.billing[id];
    _billingType = cur?.type;
    _planCtrl.text = cur?.plan ?? '';
  }

  @override
  void dispose() {
    _planCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final id = widget.agent['id'] as String;
    final label = (widget.agent['label'] ?? id).toString();
    final installed = widget.agent['installed'] == true;
    final connected = widget.agent['connected'] == true;
    final isManual = widget.agent['mode'] == 'manual';
    final source = widget.agent['server_source']?.toString();
    final problem = widget.agent['problem']?.toString();
    final guide = widget.state.guides[id];

    final statusText = connected
        ? (source == 'plugin'
              ? i18n.tr('agentConnectedPlugin')
              : i18n.tr('agentConnected'))
        : (installed ? i18n.tr('agentDisconnected') : i18n.tr('agentNotFound'));
    final agentLive = worksOfAgent(widget.state.liveWorks, id);
    final receivingNow = widget.state.isAgentReceivingNow(id);
    final activity = widget.state.agentActivity[id];
    final runningGreen = markColorsOf(context).running;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        statusText,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: i18n.tr('back'),
                  onPressed: () => widget.state.selectAgent(null),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
            if (receivingNow) ...[
              const SizedBox(height: 10),
              Container(
                key: ValueKey('agent-detail-active-$id'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: runningGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: runningGreen.withValues(alpha: 0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: runningGreen,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          i18n.tr('mapReceivingData'),
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: runningGreen,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (agentLive.isNotEmpty)
                      for (final w in agentLive)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  (w['title'] ?? '').toString(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                formatClock(
                                  liveWorkSeconds(
                                    w,
                                    widget.state.snapshotAtMs,
                                    widget.state.nowMs,
                                  ),
                                ),
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        )
                    else if (activity != null)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              activity.lastTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            widget.state.formatAgeShort(activity.lastAt),
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ] else if (activity != null && activity.works > 0) ...[
              const SizedBox(height: 8),
              Text(
                i18n.tr('agentLastData', [
                  widget.state.formatAgeShort(activity.lastAt),
                  i18n.trn('worksN', activity.works),
                ]),
                key: ValueKey('agent-detail-last-data-$id'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ] else if (connected) ...[
              const SizedBox(height: 8),
              Text(
                i18n.tr('agentNoDataYet'),
                key: ValueKey('agent-detail-no-data-$id'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (problem != null && problem.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                problem,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.error,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (!isManual)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!connected)
                    FilledButton(
                      onPressed: installed ? () => widget.state.connect(id) : null,
                      child: Text(i18n.tr('connect')),
                    )
                  else
                    OutlinedButton(
                      onPressed: () => widget.state.disconnect(id),
                      child: Text(i18n.tr('disconnect')),
                    ),
                  TextButton(
                    onPressed: () => widget.state.toggleGuide(id),
                    child: Text(i18n.tr('whatDoesThisChange')),
                  ),
                ],
              ),
            if (isManual || widget.state.guideOpen) ...[
              const Divider(height: 24),
              _GuideSection(
                guide: guide ?? widget.state.ensureGuide(id),
                i18n: i18n,
              ),
            ],
            const Divider(height: 24),
            Text(
              i18n.tr('paymentType'),
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              isExpanded: true,
              initialValue: _billingType,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                DropdownMenuItem(value: null, child: Text(i18n.tr('billUnset'))),
                DropdownMenuItem(value: 'subscription', child: Text(i18n.tr('billSubscription'))),
                DropdownMenuItem(value: 'per_use', child: Text(i18n.tr('billPerUse'))),
                DropdownMenuItem(value: 'local', child: Text(i18n.tr('billLocal'))),
                DropdownMenuItem(value: 'free', child: Text(i18n.tr('billFree'))),
              ],
              onChanged: (val) => setState(() => _billingType = val),
            ),
            if (_billingType == 'subscription') ...[
              const SizedBox(height: 8),
              TextField(
                controller: _planCtrl,
                maxLength: billingPlanCap,
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  labelText: i18n.tr('planLabel'),
                  hintText: i18n.tr('planHint'),
                  counterText: '',
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton.tonal(
                  onPressed: () => widget.state.saveBilling(
                    id,
                    type: _billingType,
                    plan: _billingType == 'subscription' ? _planCtrl.text : null,
                  ),
                  child: Text(i18n.tr('saveBilling')),
                ),
                if (widget.state.billingMessage != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.state.billingMessage!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: widget.state.billingError
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              i18n.tr('billingDisclaimer'),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const Divider(height: 24),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            i18n.tr('tokenCollectionTitle'),
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                          Builder(
                            builder: (context) {
                              final hasLogs = sessionImportAgentIds.contains(id);
                              return Container(
                                key: ValueKey('agent-token-source-$id'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: hasLogs
                                      ? scheme.primaryContainer
                                      : scheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  hasLogs
                                      ? i18n.tr('tokenSourceMcpAndLogs')
                                      : i18n.tr('tokenSourceMcpOnly'),
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(
                                        color: hasLogs
                                            ? scheme.onPrimaryContainer
                                            : scheme.onSurfaceVariant,
                                      ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        i18n.tr('tokenCollectionAgentHint'),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Switch(
                  key: ValueKey('agent-token-collection-$id'),
                  value: widget.state.isTokenCollectionEnabledFor(id),
                  onChanged: widget.state.settingsProblem != null
                      ? null
                      : (enabled) => widget.state.setTokenCollection(
                          id,
                          enabled: enabled,
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _GuideSection extends StatelessWidget {
  const _GuideSection({required this.guide, required this.i18n});

  final Map<String, Object?>? guide;
  final dynamic i18n;

  void _copy(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(i18n.tr('copied')),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (guide == null) return const SizedBox.shrink();
    final steps = (guide!['steps'] as List? ?? const []).cast<String>();
    final snippet = (guide!['config_snippet'] ?? '').toString();
    final ruleText = (guide!['rule_text'] ?? '').toString();
    final mono = monoFontOf(context);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          (guide!['title'] ?? '').toString(),
          style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          i18n.tr('guideEnglishNote'),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              steps.length > 1 ? '${i + 1}. ${steps[i]}' : steps[i],
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (snippet.isNotEmpty) ...[
          const SizedBox(height: 8),
          _CodeCopyBox(
            code: snippet,
            monoFont: mono,
            copyLabel: i18n.tr('copy'),
            onCopy: () => _copy(context, snippet),
          ),
        ],
        if (ruleText.isNotEmpty) ...[
          const SizedBox(height: 8),
          _CodeCopyBox(
            code: ruleText,
            monoFont: mono,
            copyLabel: i18n.tr('copy'),
            onCopy: () => _copy(context, ruleText),
          ),
        ],
      ],
    );
  }
}

class _CodeCopyBox extends StatelessWidget {
  const _CodeCopyBox({
    required this.code,
    required this.monoFont,
    required this.copyLabel,
    required this.onCopy,
  });

  final String code;
  final String monoFont;
  final String copyLabel;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectableText(
            code,
            style: TextStyle(fontFamily: monoFont, fontSize: 12),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onCopy,
              icon: const Icon(Icons.copy, size: 14),
              label: Text(copyLabel),
            ),
          ),
        ],
      ),
    );
  }
}
