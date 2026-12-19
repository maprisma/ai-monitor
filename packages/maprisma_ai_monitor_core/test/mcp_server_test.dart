import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;
  late int clockNow;

  McpServer makeServer({
    bool Function()? historyAllowed,
    int? ownerPid,
    int? ownerStarttime,
    bool useOwnStarttime = false,
    Store Function(String? dataDir)? storeFactory,
    List<String>? logs,
  }) => McpServer(
    storeFactory:
        storeFactory ??
        (dir) => openStore(
          dataDir: dir ?? dataDir,
          environment: env,
          clock: () => clockNow,
        ),
    historyAllowed:
        historyAllowed ?? () => agentsReadHistory(environment: env),
    dataDir: dataDir,
    ownerPid: ownerPid ?? 4242,
    ownerStarttime: ownerStarttime ?? (useOwnStarttime ? null : 99001),
    useOwnStarttime: useOwnStarttime,
    logSink: logs != null ? logs.add : (_) {},
  );

  Map<String, Object?> req(Object? id, String method, [Map<String, Object?>? params]) => {
    'jsonrpc': '2.0',
    'id': id,
    'method': method,
    'params': ?params,
  };

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-mcp-test-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
    };
    dataDir = defaultDataDir(environment: env);
    clockNow = 1796500000;
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  group('Handshake, protocol negotiation, and JSON-RPC validation', () {
    test('initialize negotiates supported protocol version and cleans hostile clientInfo', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      final res = server.handleMessage(
        req(1, 'initialize', {
          'protocolVersion': '2025-03-26',
          'clientInfo': {
            'name': 'claude-code\x00\n\x1b[31m',
            'version': '1.2.3\r\n',
          },
        }),
      )!;
      final result = res['result'] as Map<String, Object?>;
      expect(result['protocolVersion'], '2025-03-26');
      expect((result['serverInfo'] as Map)['name'], mcpServerName);
      expect(result['instructions'], mcpInstructions);
      expect(server.clientName, 'claude-code   [31m');
      expect(server.clientVersion, '1.2.3');

      // Unknown protocol version falls back to latest.
      final res2 = server.handleMessage(
        req(2, 'initialize', {'protocolVersion': '1999-01-01'}),
      )!;
      expect((res2['result'] as Map)['protocolVersion'], mcpLatestProtocol);

      // Ping & unknown method.
      expect((server.handleMessage(req(3, 'ping'))!)['result'], isEmpty);
      final err = server.handleMessage(req(4, 'nope/method'))!;
      expect((err['error'] as Map)['code'], jsonRpcMethodNotFound);
    });

    test('invalid requests, notifications, client responses, and batches', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      // Non-object, bad jsonrpc, null id, missing method, non-object params.
      expect((server.handleMessage('bad')!['error'] as Map)['code'], jsonRpcInvalidRequest);
      expect(
        (server.handleMessage({'jsonrpc': '1.0', 'id': 1, 'method': 'ping'})!['error'] as Map)['code'],
        jsonRpcInvalidRequest,
      );
      expect(
        (server.handleMessage({'jsonrpc': '2.0', 'id': null, 'method': 'ping'})!['error'] as Map)['code'],
        jsonRpcInvalidRequest,
      );
      expect(
        (server.handleMessage({'jsonrpc': '2.0', 'id': 1})!['error'] as Map)['code'],
        jsonRpcInvalidRequest,
      );
      expect(
        (server.handleMessage({'jsonrpc': '2.0', 'id': 1, 'method': 'ping', 'params': []})!['error']
            as Map)['code'],
        jsonRpcInvalidParams,
      );

      // Notifications & client responses produce no reply.
      expect(
        server.handleMessage({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
        isNull,
      );
      expect(
        server.handleMessage({'jsonrpc': '2.0', 'id': 9, 'result': {}}),
        isNull,
      );

      // Batches: empty rejected, >32 rejected, notifications-only returns null, mixed returns list.
      expect((server.handlePayload(<Object?>[]) as Map)['error'], isNotNull);
      expect(
        (server.handlePayload(List.generate(mcpMaxBatch + 1, (i) => req(i, 'ping'))) as Map)['error'],
        isNotNull,
      );
      expect(
        server.handlePayload([
          {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        ]),
        isNull,
      );
      final batchRes = server.handlePayload([
        req(1, 'ping'),
        {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        req(2, 'ping'),
      ]) as List;
      expect(batchRes.length, 2);
    });
  });

  group('Write-only default & live read opt-in enforcement', () {
    test('default lists only write tools, no resources, and finish_and_summarize only', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      final tools = ((server.handleMessage(req(1, 'tools/list'))!['result'] as Map)['tools'] as List)
          .map((t) => (t as Map)['name'])
          .toList();
      expect(tools, ['work_start', 'work_update', 'work_finish', 'work_log']);

      final resources =
          ((server.handleMessage(req(2, 'resources/list'))!['result'] as Map)['resources'] as List);
      expect(resources, isEmpty);

      final prompts =
          ((server.handleMessage(req(3, 'prompts/list'))!['result'] as Map)['prompts'] as List)
              .map((p) => (p as Map)['name'])
              .toList();
      expect(prompts, ['finish_and_summarize']);
    });

    test('read tools, resources, and work_digest return fixed refusal with zero data when off', () {
      // Seed work first.
      final seedStore = openStore(dataDir: dataDir, environment: env, clock: () => clockNow);
      seedStore.log('Secret Project Alpha', 'Confidential summary', topic: 'Secret');
      seedStore.close();

      // Even with invalid arguments and no store, refusal comes first with zero data!
      final server = makeServer(
        storeFactory: (_) => throw StoreError('db should not be touched'),
      );
      server.startup();
      addTearDown(server.shutdown);

      for (final toolName in const ['work_list', 'work_report']) {
        final res = server.handleMessage(
          req(1, 'tools/call', {
            'name': toolName,
            'arguments': {'days': 'INVALID'},
          }),
        )!;
        final result = res['result'] as Map<String, Object?>;
        expect(result['isError'], isTrue);
        expect(result.containsKey('structuredContent'), isFalse);
        expect(((result['content'] as List).first as Map)['text'], mcpReadRefusal);
      }

      for (final uri in const ['aimonitor://active', 'aimonitor://recent']) {
        final res = server.handleMessage(req(2, 'resources/read', {'uri': uri}))!;
        final err = res['error'] as Map<String, Object?>;
        expect(err['code'], mcpResourceNotFound);
        expect(err['message'], mcpReadRefusal);
      }

      final digestRes = server.handleMessage(
        req(3, 'prompts/get', {'name': 'work_digest', 'arguments': {'days': 99999}}),
      )!;
      final digestErr = digestRes['error'] as Map<String, Object?>;
      expect(digestErr['code'], jsonRpcInvalidParams);
      expect(digestErr['message'], mcpReadRefusal);
    });

    test('switch is read on every request and a throwing reader stays off', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      server.store!.log('Task One', 'Summary one.', topic: 'Docs');

      // Initially off.
      expect(
        ((server.handleMessage(req(1, 'tools/list'))!['result'] as Map)['tools'] as List).length,
        4,
      );

      // Flip ON in config.json -> takes effect immediately on the very next request!
      writeAgentsReadHistory(true, environment: env);
      expect(
        ((server.handleMessage(req(2, 'tools/list'))!['result'] as Map)['tools'] as List).length,
        6,
      );
      expect(
        ((server.handleMessage(req(3, 'resources/list'))!['result'] as Map)['resources'] as List)
            .length,
        2,
      );
      final listRes = server.handleMessage(
        req(4, 'tools/call', {'name': 'work_list', 'arguments': {'days': 7}}),
      )!['result'] as Map<String, Object?>;
      expect(listRes['isError'], isFalse);
      expect(((listRes['content'] as List).first as Map)['text'], contains('Task One'));

      final repRes = server.handleMessage(
        req(5, 'tools/call', {'name': 'work_report', 'arguments': {'days': 7}}),
      )!['result'] as Map<String, Object?>;
      expect(repRes['isError'], isFalse);

      final rRead = server.handleMessage(
        req(6, 'resources/read', {'uri': 'aimonitor://recent'}),
      )!['result'] as Map<String, Object?>;
      expect(((rRead['contents'] as List).first as Map)['text'], contains('Task One'));

      final digest = server.handleMessage(
        req(7, 'prompts/get', {'name': 'work_digest', 'arguments': {'days': 14}}),
      )!['result'] as Map<String, Object?>;
      expect(digest['description'], contains('14 days'));

      // Flip OFF -> refused immediately!
      writeAgentsReadHistory(false, environment: env);
      final refused = server.handleMessage(
        req(8, 'tools/call', {'name': 'work_list', 'arguments': {}}),
      )!['result'] as Map<String, Object?>;
      expect(refused['isError'], isTrue);
      expect(((refused['content'] as List).first as Map)['text'], mcpReadRefusal);

      // Failing switch reader = off.
      final logs = <String>[];
      final throwingServer = makeServer(
        historyAllowed: () => throw StateError('boom'),
        logs: logs,
      );
      expect(throwingServer.readHistoryAllowed(), isFalse);
      expect(logs, isNotEmpty);
    });
  });

  group('Write tools, owner isolation, muted topics, and billing redaction', () {
    test('work_start/update/finish/log happy path, integral float, and no billing in write result', () {
      writeBilling('claude', type: 'subscription', plan: 'Claude Max', environment: env);
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      server.handleMessage(
        req(1, 'initialize', {
          'protocolVersion': '2025-06-18',
          'clientInfo': {'name': 'claude-code', 'version': '2.0'},
        }),
      );

      final startRes = server.handleMessage(
        req(2, 'tools/call', {
          'name': 'work_start',
          'arguments': {'title': 'Write release notes', 'topic': 'Release'},
        }),
      )!['result'] as Map<String, Object?>;
      expect(startRes['isError'], isFalse);
      final started = startRes['structuredContent'] as Map<String, Object?>;
      expect(started['agent'], 'Claude Code');
      expect(started.containsKey('billing'), isFalse);
      expect(started.containsKey('billing_plan'), isFalse);

      clockNow += 120;
      final updRes = server.handleMessage(
        req(3, 'tools/call', {
          'name': 'work_update',
          'arguments': {'input_tokens': 500.0, 'note': 'draft ready'},
        }),
      )!['result'] as Map<String, Object?>;
      expect(updRes['isError'], isFalse);
      expect((updRes['structuredContent'] as Map)['input_tokens'], 500);

      clockNow += 60;
      final finRes = server.handleMessage(
        req(4, 'tools/call', {
          'name': 'work_finish',
          'arguments': {
            'summary': 'Prepared clear release notes.',
            'highlights': ['Listed new features'],
          },
        }),
      )!['result'] as Map<String, Object?>;
      expect(finRes['isError'], isFalse);
      final finished = finRes['structuredContent'] as Map<String, Object?>;
      expect(finished['status'], 'done');
      expect(finished['active_seconds'], 180);
      expect(finished.containsKey('billing'), isFalse);

      // Billing was still stored in SQLite for Stats!
      expect(server.store!.get(started['id'])!['billing'], 'subscription');
      expect(server.store!.get(started['id'])!['billing_plan'], 'Claude Max');

      final logRes = server.handleMessage(
        req(5, 'tools/call', {
          'name': 'work_log',
          'arguments': {'title': 'Quick reply', 'summary': 'Answered an email.'},
        }),
      )!['result'] as Map<String, Object?>;
      expect(logRes['isError'], isFalse);
      expect((logRes['structuredContent'] as Map)['active_seconds'], 300);
    });

    test('two servers cannot touch each others works and muted topic is non-error', () {
      final s1 = makeServer(ownerPid: 1001, ownerStarttime: 11111);
      final s2 = makeServer(ownerPid: 1002, ownerStarttime: 22222);
      s1.startup();
      s2.startup();
      addTearDown(() {
        s1.shutdown();
        s2.shutdown();
      });

      final started = (s1.handleMessage(
        req(1, 'tools/call', {
          'name': 'work_start',
          'arguments': {'title': 'Server 1 private task'},
        }),
      )!['result'] as Map)['structuredContent'] as Map<String, Object?>;

      final hijack = s2.handleMessage(
        req(2, 'tools/call', {
          'name': 'work_finish',
          'arguments': {'work_id': started['id'], 'summary': 'hijacked'},
        }),
      )!['result'] as Map<String, Object?>;
      expect(hijack['isError'], isTrue);
      expect(((hijack['content'] as List).first as Map)['text'], isNot(contains('Server 1')));

      // Muted topic returns isError: false with NOT_RECORDED_TEXT and no structuredContent.
      writeMutedTopic('Private Diary', mute: true, environment: env);
      final muted = s1.handleMessage(
        req(3, 'tools/call', {
          'name': 'work_start',
          'arguments': {'title': 'Secret', 'topic': 'private diary'},
        }),
      )!['result'] as Map<String, Object?>;
      expect(muted['isError'], isFalse);
      expect(muted.containsKey('structuredContent'), isFalse);
      expect(((muted['content'] as List).first as Map)['text'], mcpNotRecordedText);
    });

    test('bad arguments return tool errors without crashing', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      final bad1 = server.handleMessage(
        req(1, 'tools/call', {
          'name': 'work_start',
          'arguments': {'title': 'ok', 'bogus': 1},
        }),
      )!['result'] as Map<String, Object?>;
      expect(bad1['isError'], isTrue);

      final bad2 = server.handleMessage(
        req(2, 'tools/call', {'name': 'work_start', 'arguments': 'not-an-object'}),
      )!['result'] as Map<String, Object?>;
      expect(bad2['isError'], isTrue);

      final bad3 = server.handleMessage(
        req(3, 'tools/call', {
          'name': 'work_log',
          'arguments': {'title': 'a', 'summary': 'b', 'started_at': 'not-a-date'},
        }),
      )!['result'] as Map<String, Object?>;
      expect(bad3['isError'], isTrue);
    });
  });

  group('Streaming transport: oversized lines, malformed JSON, and EOF auto-close', () {
    test('oversized line is discarded cleanly and subsequent valid line succeeds', () async {
      final server = makeServer();
      final outLines = <String>[];
      final controller = StreamController<List<int>>();

      final done = server.serve(
        controller.stream,
        (bytes) => outLines.add(utf8.decode(bytes)),
      );

      // Send > 512 KiB in chunks without buffering it whole, then newline, then valid ping.
      final chunk = List<int>.filled(65536, 0x61); // 'a'
      for (var i = 0; i < 10; i++) {
        controller.add(chunk);
      }
      controller.add(utf8.encode('\n'));
      controller.add(utf8.encode('{bad json\n'));
      controller.add(utf8.encode('${jsonEncode(req(7, 'ping'))}\r\n'));
      controller.add(utf8.encode(jsonEncode(req(8, 'ping')))); // last line without \n
      await controller.close();
      expect(await done, 0);

      expect(outLines.length, 4);
      final r0 = jsonDecode(outLines[0]) as Map<String, Object?>;
      final r1 = jsonDecode(outLines[1]) as Map<String, Object?>;
      final r2 = jsonDecode(outLines[2]) as Map<String, Object?>;
      final r3 = jsonDecode(outLines[3]) as Map<String, Object?>;
      expect((r0['error'] as Map)['code'], jsonRpcParseError);
      expect((r0['error'] as Map)['message'], contains('longer than'));
      expect((r1['error'] as Map)['code'], jsonRpcParseError);
      expect(r2['id'], 7);
      expect(r3['id'], 8);
    });

    test('EOF automatically closes owned open works', () async {
      final server = makeServer(ownerPid: 7777, ownerStarttime: 55555);
      final outLines = <String>[];
      final input = Stream<List<int>>.fromIterable([
        utf8.encode(
          '${jsonEncode(req(1, 'tools/call', {'name': 'work_start', 'arguments': {'title': 'Left open'}}))}\n',
        ),
      ]);

      expect(
        await server.serve(input, (b) => outLines.add(utf8.decode(b))),
        0,
      );

      final res = jsonDecode(outLines.single) as Map<String, Object?>;
      final workId = ((res['result'] as Map)['structuredContent'] as Map)['id'] as String;

      final verifyStore = openStore(dataDir: dataDir, environment: env, clock: () => clockNow);
      addTearDown(verifyStore.close);
      final saved = verifyStore.get(workId)!;
      expect(saved['status'], 'done');
      expect(saved['outcome'], 'auto_closed');
    });
  });

  group('Compiled native AOT binary smoke test', () {
    test('dart compile exe produces working standalone stdio MCP binary with EOF auto-close', () async {
      final pkgDir = Directory.current.path;
      final binOut = p.join(tempHome.path, 'maprisma-ai-monitor-mcp');
      final compile = await Process.run(
        Platform.resolvedExecutable,
        ['compile', 'exe', 'bin/maprisma_ai_monitor_mcp.dart', '-o', binOut],
        workingDirectory: pkgDir,
      );
      expect(compile.exitCode, 0, reason: '${compile.stdout}\n${compile.stderr}');

      final proc = await Process.start(binOut, const [], environment: env);
      final lines = <String>[];
      final outSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(lines.add);

      proc.stdin.writeln(
        jsonEncode(
          req(1, 'initialize', {
            'protocolVersion': '2025-06-18',
            'clientInfo': {'name': 'claude-code', 'version': '1.0'},
          }),
        ),
      );
      proc.stdin.writeln(jsonEncode(req(2, 'tools/list')));
      proc.stdin.writeln(
        jsonEncode(
          req(3, 'tools/call', {
            'name': 'work_start',
            'arguments': {'title': 'AOT binary smoke test', 'topic': 'Testing'},
          }),
        ),
      );
      await proc.stdin.flush();
      await proc.stdin.close();

      expect(await proc.exitCode, 0);
      await outSub.cancel();
      expect(lines.length, 3);

      final init = jsonDecode(lines[0]) as Map<String, dynamic>;
      expect(init['result']['serverInfo']['name'], mcpServerName);

      final tools = (jsonDecode(lines[1])['result']['tools'] as List)
          .map((t) => t['name'])
          .toList();
      expect(tools, ['work_start', 'work_update', 'work_finish', 'work_log']);

      final workId = jsonDecode(lines[2])['result']['structuredContent']['id'] as String;
      final verifyStore = openStore(dataDir: dataDir, environment: env);
      addTearDown(verifyStore.close);
      final saved = verifyStore.get(workId)!;
      expect(saved['status'], 'done');
      expect(saved['outcome'], 'auto_closed');
      expect(saved['agent'], 'Claude Code');
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('Task 07: topic groups in work_list / work_report', () {
    test('group filter and group_by group, strict schema, read opt-in still required', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);
      server.store!.log('Site', 'S', topic: 'Website', agent: 'Claude Code');
      server.store!.log('Mails', 'S', topic: 'Email', agent: 'Claude Code');

      Map<String, Object?> call(int id, String name, Map<String, Object?> args) =>
          server.handleMessage(
            req(id, 'tools/call', {'name': name, 'arguments': args}),
          )!['result'] as Map<String, Object?>;

      // Still behind agents_read_history.
      final refused = call(1, 'work_list', {'group': 'coding'});
      expect(refused['isError'], isTrue);

      writeAgentsReadHistory(true, environment: env);
      final tools = ((server.handleMessage(req(2, 'tools/list'))!['result'] as Map)['tools']
              as List)
          .cast<Map<String, Object?>>();
      final report = tools.firstWhere((t) => t['name'] == 'work_report');
      final props = (report['inputSchema'] as Map)['properties'] as Map;
      expect((props['group_by'] as Map)['enum'], contains('group'));
      expect(props.containsKey('group'), isTrue);
      final list = tools.firstWhere((t) => t['name'] == 'work_list');
      expect(((list['inputSchema'] as Map)['properties'] as Map).containsKey('group'), isTrue);
      final start = tools.firstWhere((t) => t['name'] == 'work_start');
      expect(((start['inputSchema'] as Map)['properties'] as Map).containsKey('group'), isFalse);

      final listed = call(3, 'work_list', {'group': 'mail', 'days': 7});
      expect(listed['isError'], isFalse);
      final works = ((listed['structuredContent'] as Map)['works'] as List)
          .cast<Map<String, Object?>>();
      expect(works.map((w) => w['title']), ['Mails']);
      expect(works.single['group'], 'mail');

      final grouped = call(4, 'work_report', {'group_by': 'group', 'days': 7});
      expect(grouped['isError'], isFalse);
      expect(((grouped['content'] as List).first as Map)['text'], contains('## By group'));
      final rows = ((grouped['structuredContent'] as Map)['groups'] as List)
          .cast<Map<String, Object?>>();
      expect(rows.map((r) => r['id']).toSet(), {'coding', 'mail'});

      final bad = call(5, 'work_report', {'group_by': 'week'});
      expect(bad['isError'], isTrue);
      final badId = call(6, 'work_list', {'group': 'Not An Id'});
      expect(badId['isError'], isTrue);
      final unknownArg = server.handleMessage(
        req(7, 'tools/call', {
          'name': 'work_start',
          'arguments': {'title': 'x', 'group': 'coding'},
        }),
      )!;
      final unknownResult = unknownArg['result'] as Map<String, Object?>?;
      expect(unknownArg['error'] != null || unknownResult?['isError'] == true, isTrue);
    });

    test('round 3: group "" is no filter; case, unknown id and length are errors', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);
      server.store!.log('Site', 'S', topic: 'Website', agent: 'Claude Code');
      server.store!.log('Mails', 'S', topic: 'Email', agent: 'Claude Code');
      writeAgentsReadHistory(true, environment: env);

      Map<String, Object?> call(int id, String name, Map<String, Object?> args) =>
          server.handleMessage(
            req(id, 'tools/call', {'name': name, 'arguments': args}),
          )!['result'] as Map<String, Object?>;

      final all = call(1, 'work_list', {'group': '', 'days': 7});
      expect(all['isError'], isFalse);
      expect(((all['structuredContent'] as Map)['works'] as List).length, 2);
      final allReport = call(2, 'work_report', {'group': '', 'group_by': 'group', 'days': 7});
      expect(allReport['isError'], isFalse);

      for (final bad in ['CODING', 'g-00000000', 'a' * 33]) {
        expect(call(3, 'work_list', {'group': bad})['isError'], isTrue, reason: bad);
        expect(call(4, 'work_report', {'group': bad})['isError'], isTrue, reason: bad);
      }
    });

    test('work_update, work_finish, and work_log persist cache and reasoning tokens', () {
      final server = makeServer();
      server.startup();
      addTearDown(server.shutdown);

      Map<String, Object?> call(int id, String name, Map<String, Object?> args) =>
          server.handleMessage(
            req(id, 'tools/call', {'name': name, 'arguments': args}),
          )!['result'] as Map<String, Object?>;

      final started = call(1, 'work_start', {'title': 'Cache test', 'agent': 'Pi'});
      final wid = (started['structuredContent'] as Map)['id'] as String;

      final updated = call(2, 'work_update', {
        'work_id': wid,
        'cache_read_tokens': 1200,
        'cache_write_tokens': 300,
        'reasoning_tokens': 80,
      });
      expect(updated['isError'], isFalse);
      final uData = updated['structuredContent'] as Map;
      expect(uData['cache_read_tokens'], 1200);
      expect(uData['cache_write_tokens'], 300);
      expect(uData['reasoning_tokens'], 80);

      final finished = call(3, 'work_finish', {
        'work_id': wid,
        'summary': 'Completed cache test.',
        'cache_read_tokens': 2400,
        'cache_write_tokens': 400,
        'reasoning_tokens': 110,
      });
      expect(finished['isError'], isFalse);
      final fData = finished['structuredContent'] as Map;
      expect(fData['cache_read_tokens'], 2400);
      expect(fData['cache_write_tokens'], 400);
      expect(fData['reasoning_tokens'], 110);

      final logged = call(4, 'work_log', {
        'title': 'Logged cache work',
        'summary': 'Logged with cache breakdown.',
        'agent': 'Pi',
        'input_tokens': 500,
        'output_tokens': 100,
        'cache_read_tokens': 3000,
        'cache_write_tokens': 250,
        'reasoning_tokens': 95,
      });
      expect(logged['isError'], isFalse);
      final lData = logged['structuredContent'] as Map;
      expect(lData['cache_read_tokens'], 3000);
      expect(lData['cache_write_tokens'], 250);
      expect(lData['reasoning_tokens'], 95);
    });
  });
}
