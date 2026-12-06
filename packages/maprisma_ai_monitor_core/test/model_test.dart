import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:test/test.dart';

void main() {
  test('matchAgent, agentInitials, agentColorHex, and worksOfAgent', () {
    const names = {
      'claude-code': 'claude',
      'Claude Code': 'claude',
      'antigravity': 'agy',
      'agy': 'agy',
      'Antigravity (agy)': 'agy',
      'gemini-cli': 'gemini',
      'Gemini CLI': 'gemini',
      'opencode': 'opencode',
      'OpenCode': 'opencode',
      'copilot': 'copilot',
      'GitHub Copilot CLI': 'copilot',
      'LM Studio': 'lmstudio',
      'lmstudio': 'lmstudio',
      'lms': 'lmstudio',
      'codex-mcp-client': 'codex',
      'Codex': 'codex',
      'goose': 'goose',
      'antigravity-client': 'agy',
      'gemini-cli-mcp-client': 'gemini',
      '': '',
      'unknown-thing': '',
      'agyle': '',
      'helms': '',
    };
    for (final e in names.entries) {
      expect(matchAgent(e.key), e.value, reason: e.key);
    }
    expect(matchAgent(null), '');

    expect(agentInitials('claude', 'Claude Code'), 'Cl');
    expect(agentInitials('x', 'Zed Editor'), 'ZE');
    expect(agentInitials('x', 'zed'), 'Ze');
    expect(agentColorHex('Claude Code'), '#d97757');
    expect(agentColorHex('zed'), agentColorHex('zed'));
    expect(agentColorHex('zed'), matches(RegExp(r'^#[0-9a-f]{6}$')));

    final live = <Map<String, Object?>>[
      {'id': '1', 'agent': 'claude-code'},
      {'id': '2', 'agent': 'goose'},
      {'id': '3', 'agent': null},
    ];
    expect(worksOfAgent(live, 'claude').map((w) => w['id']), ['1']);
  });

  test('ringPoints, computeMapGeometry, and computeDropAction', () {
    final pts = ringPoints(4, 100, 100, 50);
    expect(pts[0].x, closeTo(100, 1e-9));
    expect(pts[0].y, closeTo(50, 1e-9));
    expect(pts[1].x, closeTo(150, 1e-9));
    expect(pts[1].y, closeTo(100, 1e-9));
    expect(ringPoints(0, 0, 0, 1), isEmpty);

    final geom = computeMapGeometry(500, 420);
    expect(geom.cx, 250);
    expect(geom.cy, 210);
    expect(geom.height, 420);
    expect(geom.ringR, greaterThan(geom.hubR));

    // Fit mode (narrow layout): tight vertical height with top node edge == pad.
    final fitGeom = computeMapGeometry(400, 0, unit: 1, labelH: 19, fit: true);
    expect(fitGeom.nodeD, closeTo(54, 1e-6));
    expect(fitGeom.hubR, closeTo(48, 1e-6));
    expect(fitGeom.ringR, closeTo(119, 1e-6));
    expect(fitGeom.height, closeTo(343.4, 1e-6));
    expect(fitGeom.cy, closeTo(162.2, 1e-6));
    expect(
      fitGeom.cy - fitGeom.ringR - fitGeom.nodeD / 2,
      closeTo(fitGeom.pad, 1e-6),
    );

    // Wide layout: ringR capped at 180, vertically centered accounting for labelH.
    final wideGeom = computeMapGeometry(700, 800, labelH: 19);
    expect(wideGeom.ringR, closeTo(180, 1e-6));
    expect(wideGeom.cy, closeTo(390.5, 1e-6));
    expect(wideGeom.height, 800);

    // 4K maximized screen: ringR remains capped at 180.
    final maxGeom = computeMapGeometry(2000, 1800, labelH: 19);
    expect(maxGeom.ringR, closeTo(180, 1e-6));
    expect(maxGeom.cx, 1000);
    expect(maxGeom.cy, closeTo(890.5, 1e-6));

    expect(
      computeDropAction(
        dropX: 105,
        dropY: 100,
        hubX: 100,
        hubY: 100,
        hubRadius: 30,
        ringRadius: 110,
        connected: false,
      ),
      'connect',
    );
    expect(
      computeDropAction(
        dropX: 105,
        dropY: 100,
        hubX: 100,
        hubY: 100,
        hubRadius: 30,
        ringRadius: 110,
        connected: true,
      ),
      'none',
    );
    expect(
      computeDropAction(
        dropX: 260,
        dropY: 100,
        hubX: 100,
        hubY: 100,
        hubRadius: 30,
        ringRadius: 110,
        connected: true,
        reach: 200,
      ),
      'disconnect',
    );
  });

  test('liveWorkSeconds, formatClock, splitHm, computeDayBlocks 2-lane overlap, dailyBars, collect', () {
    expect(
      liveWorkSeconds({'status': 'active', 'active_seconds': 60}, 10000, 15500),
      65,
    );
    expect(
      liveWorkSeconds({'status': 'paused', 'active_seconds': 60}, 10000, 15500),
      60,
    );
    expect(formatClock(3725), '1:02:05');
    expect(splitHm(3900), (h: 1, m: 5, mm: '05'));

    // Two overlapping works on the same local day split into 2 lanes.
    final dayStart = DateTime(2026, 12, 5, 10, 0);
    final w1 = <String, Object?>{
      'id': '1',
      'agent': 'Claude Code',
      'started_at': dayStart.toUtc().toIso8601String(),
      'ended_at': dayStart.add(const Duration(hours: 2)).toUtc().toIso8601String(),
    };
    final w2 = <String, Object?>{
      'id': '2',
      'agent': 'Antigravity',
      'started_at': dayStart.add(const Duration(hours: 1)).toUtc().toIso8601String(),
      'ended_at': dayStart.add(const Duration(hours: 3)).toUtc().toIso8601String(),
    };
    final blocks = computeDayBlocks(
      [w1, w2],
      '2026-12-05',
      dayStart.add(const Duration(hours: 4)).millisecondsSinceEpoch,
      splitLanes: true,
    );
    expect(blocks.length, 2);
    expect(blocks[0].lanes, 2);
    expect(blocks[0].lane, 0);
    expect(blocks[1].lane, 1);

    final barsRes = computeDailyBars(
      [
        {
          'day': '2026-12-04',
          'active_seconds': 600,
          'by_agent': {'Claude Code': 600},
        },
        {
          'day': '2026-12-05',
          'active_seconds': 1200,
          'by_agent': {'Claude Code': 800, 'Antigravity': 400},
        },
      ],
      7,
    );
    expect(barsRes.maxSeconds, 1200);
    expect(barsRes.bars.last.parts.length, 2);

    final collected = collectFilterValues(
      [
        {
          'day': '2026-12-05',
          'works': [
            {'topic': 'Website'},
            {'topic': 'website'},
            {'topic': 'Taxes'},
          ],
        },
      ],
      'topic',
      ['Garden'],
    );
    expect(collected, ['Garden', 'Taxes', 'Website']);

    final sig = snapshotSignature(
      today: {
        'day': '2026-12-05',
        'live': [
          {'id': 'w-1', 'status': 'active'},
        ],
        'done': [],
      },
      stats7: {
        'totals': {'works': 3},
      },
    );
    expect(sig, '2026-12-05|w-1:active||3');
  });
}
