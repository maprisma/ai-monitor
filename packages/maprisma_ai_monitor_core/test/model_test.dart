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

  group('topic clustering', () {
    Map<String, Object?> work(
      String id,
      String topic, {
      String group = 'coding',
      String agent = 'Antigravity',
      int secs = 60,
      String started = '2026-12-11T10:00:00Z',
    }) => {
      'id': id,
      'title': 'Task $id',
      'topic': topic,
      'group': group,
      'agent': agent,
      'active_seconds': secs,
      'started_at': started,
    };

    test('clusters shared prefix families and suffix-absorbed topics within group', () {
      final works = [
        work('w1', 'Maprisma Settings', secs: 180, started: '2026-12-11T15:00:00Z'),
        work('w2', 'Maprisma Settings Release', secs: 60, started: '2026-12-11T14:00:00Z'),
        work('w3', 'Maprisma Screenshot', secs: 1200, started: '2026-12-11T13:00:00Z'),
        work('w4', 'Gaming', group: 'uncategorised', secs: 60, started: '2026-12-11T16:00:00Z'),
        work('w5', 'Linux Gaming', group: 'uncategorised', secs: 480, started: '2026-12-11T14:30:00Z'),
        work('w6', 'Pi CLI', group: 'uncategorised', secs: 30, started: '2026-12-11T12:00:00Z'),
        work('w7', 'Pi Review', group: 'uncategorised', secs: 60, started: '2026-12-11T11:00:00Z'),
        work('w8', 'Research', group: 'research', secs: 300, started: '2026-12-11T09:00:00Z'),
      ];

      final clusters = groupWorksByTopicCluster(works);
      expect(clusters.map((c) => c.label).toList(), [
        'Gaming',
        'Maprisma',
        'Pi',
        'Research',
      ]);

      final gaming = clusters[0];
      expect(gaming.totalWorks, 2);
      expect(gaming.totalSeconds, 540);
      expect(gaming.works.map((w) => w['id']).toList(), ['w4', 'w5']);

      final maprisma = clusters[1];
      expect(maprisma.totalWorks, 3);
      expect(maprisma.totalSeconds, 1440);
      expect(maprisma.group, 'coding');
      expect(maprisma.subTopics.length, 3);

      final pi = clusters[2];
      expect(pi.totalWorks, 2);
      expect(pi.totalSeconds, 90);
    });

    test('generic stopwords like home do not falsely merge unrelated topics', () {
      final works = [
        work('w1', 'Home Assistant', group: 'home', started: '2026-12-11T10:00:00Z'),
        work('w2', 'Home Renovation', group: 'personal', started: '2026-12-11T11:00:00Z'),
      ];
      final clusters = groupWorksByTopicCluster(works);
      expect(clusters.length, 2);
      expect(clusters.map((c) => c.label).toList(), ['Home Renovation', 'Home Assistant']);
    });

    test('project family merges even when sub-topics match different default rules', () {
      final works = [
        work('w1', 'Maprisma Mail', group: 'mail', secs: 120, started: '2026-12-11T10:00:00Z'),
        work('w2', 'Maprisma Settings', group: 'system', secs: 300, started: '2026-12-11T11:00:00Z'),
        work('w3', 'Maprisma Kit', group: 'coding', secs: 600, started: '2026-12-11T12:00:00Z'),
      ];
      final clusters = groupWorksByTopicCluster(works);
      expect(clusters.length, 1);
      expect(clusters.first.label, 'Maprisma');
      expect(clusters.first.group, 'coding'); // dominant by active_seconds
      expect(clusters.first.totalWorks, 3);
    });

    test('uses Unicode topicKey parity (Straße == Strasse) and tie-breaks by id desc', () {
      final works = [
        work('w1', 'Straße', started: '2026-12-11T10:00:00Z'),
        work('w2', 'Strasse', started: '2026-12-11T10:00:00Z'),
      ];
      final clusters = groupWorksByTopicCluster(works);
      expect(clusters.length, 1);
      expect(clusters.first.totalWorks, 2);
      expect(clusters.first.works.map((w) => w['id']).toList(), ['w2', 'w1']);
    });

    test('knownTopics keeps suffix-absorbed label consistent across days', () {
      final works = [
        work('w1', 'Linux Gaming', group: 'uncategorised', started: '2026-12-11T10:00:00Z'),
      ];
      final clusters = groupWorksByTopicCluster(works, knownTopics: const ['Gaming']);
      expect(clusters.length, 1);
      expect(clusters.first.label, 'Gaming');
    });

    test('clusterTopicStats aggregates Maprisma family and handles zero-duration fallback', () {
      final rows = <Map<String, Object?>>[
        {'key': 'Maprisma', 'group': 'coding', 'works': 79, 'active_seconds': 77760},
        {'key': 'Maprisma Kit', 'group': 'coding', 'works': 31, 'active_seconds': 23940},
        {'key': 'Maprisma kits', 'group': 'coding', 'works': 3, 'active_seconds': 2400},
        {'key': 'AI Monitor', 'group': 'coding', 'works': 32, 'active_seconds': 18480},
      ];
      final clusters = clusterTopicStats(rows);
      expect(clusters.length, 2);
      expect(clusters.first.label, 'Maprisma');
      expect(clusters.first.works, 113);
      expect(clusters.first.activeSeconds, 104100);
      expect(clusters.first.rows.length, 3);
      expect(clusters.first.share, closeTo(104100 / (104100 + 18480), 0.0001));

      // Zero-duration fallback uses works / grandWorks
      final zeroRows = <Map<String, Object?>>[
        {'key': 'Maprisma Settings', 'works': 3, 'active_seconds': 0},
        {'key': 'Maprisma Mail', 'works': 1, 'active_seconds': 0},
        {'key': 'Research', 'works': 4, 'active_seconds': 0},
      ];
      final zeroClusters = clusterTopicStats(zeroRows);
      expect(zeroClusters.length, 2);
      expect(zeroClusters[0].share, closeTo(0.5, 0.0001));
      expect(zeroClusters[1].share, closeTo(0.5, 0.0001));
    });

    test('computeDayBlocks stops paused works at paused_at, clips midnight, and flags 3+ overlaps', () {
      final day = '2026-12-10';
      final nowMs = DateTime(2026, 12, 10, 20, 0).millisecondsSinceEpoch;
      final works = <Map<String, Object?>>[
        // Paused task: 08:00 to 09:00 (must NOT extend to 20:00).
        {
          'id': 'w-paused',
          'agent': 'Pi',
          'status': 'paused',
          'started_at': DateTime(2026, 12, 10, 8, 0).toUtc().toIso8601String(),
          'paused_at': DateTime(2026, 12, 10, 9, 0).toUtc().toIso8601String(),
          'ended_at': null,
        },
        // Three simultaneously overlapping tasks (12:00 - 14:00).
        {
          'id': 'w-a',
          'agent': 'Pi',
          'status': 'done',
          'started_at': DateTime(2026, 12, 10, 12, 0).toUtc().toIso8601String(),
          'ended_at': DateTime(2026, 12, 10, 14, 0).toUtc().toIso8601String(),
        },
        {
          'id': 'w-b',
          'agent': 'Claude',
          'status': 'done',
          'started_at': DateTime(2026, 12, 10, 12, 30).toUtc().toIso8601String(),
          'ended_at': DateTime(2026, 12, 10, 14, 0).toUtc().toIso8601String(),
        },
        {
          'id': 'w-c',
          'agent': 'Gemini',
          'status': 'done',
          'started_at': DateTime(2026, 12, 10, 13, 0).toUtc().toIso8601String(),
          'ended_at': DateTime(2026, 12, 10, 14, 0).toUtc().toIso8601String(),
        },
        // Ended at exact 00:00:00 of Dec 10 -> skipped.
        {
          'id': 'w-prev-end',
          'agent': 'Pi',
          'status': 'done',
          'started_at': DateTime(2026, 12, 9, 23, 0).toUtc().toIso8601String(),
          'ended_at': DateTime(2026, 12, 10, 0, 0).toUtc().toIso8601String(),
        },
      ];

      final blocks = computeDayBlocks(works, day, nowMs, splitLanes: true);
      expect(blocks.any((b) => b.work['id'] == 'w-prev-end'), isFalse);

      final pausedBlk = blocks.firstWhere((b) => b.work['id'] == 'w-paused');
      expect(pausedBlk.toMs, DateTime(2026, 12, 10, 9, 0).millisecondsSinceEpoch);

      final overflowCount = blocks.where((b) => b.overflowed).length;
      expect(overflowCount, 1);
      expect(blocks.firstWhere((b) => b.work['id'] == 'w-c').overflowed, isTrue);

      // Three consecutive 1-minute tasks must NOT trigger overflowed = true.
      final seq = <Map<String, Object?>>[
        for (var i = 0; i < 3; i++)
          {
            'id': 'seq-$i',
            'agent': 'Pi',
            'status': 'done',
            'started_at': DateTime(2026, 12, 10, 10, i).toUtc().toIso8601String(),
            'ended_at': DateTime(2026, 12, 10, 10, i + 1).toUtc().toIso8601String(),
          },
      ];
      final seqBlocks = computeDayBlocks(seq, day, nowMs, splitLanes: true);
      expect(seqBlocks.where((b) => b.overflowed), isEmpty);
    });
  });
}
