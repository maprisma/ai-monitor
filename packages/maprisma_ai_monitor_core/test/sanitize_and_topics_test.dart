import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:test/test.dart';

void main() {
  group('Secret redaction and sanitizing', () {
    test('every secret pattern is covered and redacted', () {
      final samples = <String, String>{
        'pem_private_key':
            'before -----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAK\n-----END RSA PRIVATE KEY----- after',
        'url_credentials': 'see https://alice:s3cr3tpass@example.com/path ok',
        'bearer': 'Authorization: Bearer abcdef1234567890XYZ== done',
        'sk_key': 'key sk-1234567890abcdef123456 here',
        'github_token': 'ghp_1234567890abcdefghij123456 and github_pat_1234567890abcdefghij_99',
        'google_api_key': 'AIzaSyD1234567890abcdefghijklmnopqrs',
        'slack_token': 'xoxb-1234567890-abcdef',
        'aws_access_key': 'AKIAIOSFODNN7EXAMPLE and ASIAIOSFODNN7EXAMPLE',
        'huggingface_token': 'hf_1234567890abcdefghijklmnopqrstuvwxyz',
        'jwt': 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U',
        'keyword_token': 'api_token = abcdef1234567890abcdef1234567890abcd',
        'password_assignment': 'password=mySecretValue123, ok',
      };

      expect(samples.length, secretPatterns.length);
      for (final entry in samples.entries) {
        final redacted = redactSecrets(entry.value);
        expect(
          redacted,
          contains(redactedPlaceholder),
          reason: 'Pattern ${entry.key} did not redact',
        );
      }
      expect(redactSecrets(samples['url_credentials']!), isNot(contains('s3cr3tpass')));
      expect(redactSecrets(samples['password_assignment']!), isNot(contains('mySecretValue123')));
    });

    test('plain prose is kept unchanged', () {
      const prose =
          'Drafted the Q3 newsletter, checked delivery times, and planned the holiday trip.';
      expect(sanitizeText(prose, 500), prose);
      expect(redactSecrets('Bearer of good news'), 'Bearer of good news');
      expect(redactSecrets('disk-drive-123456789012345678'), 'disk-drive-123456789012345678');
    });

    test('secret straddling the cap is still redacted before truncation', () {
      final input = '${'a' * 150} sk-1234567890abcdefghijkl';
      final cleaned = sanitizeText(input, 160);
      expect(cleaned, isNot(contains('sk-1234567')));
      expect(cleaned.length, lessThanOrEqualTo(160));
    });

    test('control chars, bidi overrides, and lone surrogates are stripped while keeping emoji', () {
      final raw = 'Hello\x00\x07\u202eWorld \ud800🎉\udc00\r\nLine 2\n\n\n\nLine 3';
      expect(sanitizeText(raw, 200), 'HelloWorld 🎉 Line 2 Line 3');
      expect(sanitizeText(raw, 200, multiline: true), 'HelloWorld 🎉\nLine 2\n\nLine 3');
    });

    test('length caps add ellipsis and odd inputs never throw', () {
      expect(sanitizeText('x' * 50, 10), '${'x' * 9}\u2026');
      expect(sanitizeText(null, 10), '');
      expect(sanitizeText(true, 10), 'true');
      expect(sanitizeText(42, 10), '42');
      expect(sanitizeText(<String, int>{'a': 1}, 10), '');
      expect(sanitizeText([0x68, 0x69], 10), 'hi');
    });

    test('huge input is bounded and fast', () {
      final huge = 'word ' * 200000;
      final sw = Stopwatch()..start();
      final out = sanitizeText(huge, 160);
      sw.stop();
      expect(out.length, lessThanOrEqualTo(160));
      expect(sw.elapsedMilliseconds, lessThan(500));
    });

    test('mdEscape escapes Markdown punctuation consistently', () {
      expect(
        mdEscape(r'a *b* _c_ `d` [e] |f| <g> #h &i \j'),
        r'a \*b\* \_c\_ \`d\` \[e\] \|f\| \<g\> \#h \&i \\j',
      );
    });
  });

  group('Topic keys, Unicode casefold, hex IDs, and LRU cache', () {
    test('exact topic keys distinguish markup while collapsing case and spaces', () {
      expect(topicKey('Q&A'), 'q&a');
      expect(topicKey('QA'), 'qa');
      expect(topicKey('Q&A'), isNot(topicKey('QA')));
      expect(topicKey('  Web   Site  '), 'web site');
      expect(topicKey(''), 'general');
      expect(topicKey(null), 'general');
      expect(topicKey('<>'), '<>');
    });

    test('full Unicode casefold matches Python str.casefold()', () {
      expect(unicodeCasefold('Straße'), 'strasse');
      expect(unicodeCasefold('STRASSE'), 'strasse');
      expect(topicKey('Straße'), topicKey('STRASSE'));
      expect(unicodeCasefold('ΟΔΥΣΣΕΥΣ'), unicodeCasefold('οδυσσεύς'.replaceAll('ύ', 'υ')));
      expect(unicodeCasefold('ﬁle'), 'file');
    });

    test('topicKey is a fixed point even for secret-shaped topics', () {
      for (final raw in [
        'Website',
        'Q&A',
        'Straße 2026',
        'password=secret',
        'sk-1234567890abcdefghijklmnop',
        'a' * 100,
        '<>',
      ]) {
        final k = topicKey(raw);
        expect(topicKey(k), k, reason: 'not fixed point for $raw');
        expect(k.runes.length, lessThanOrEqualTo(fieldCaps['topic']!));
      }
    });

    test('topicLoose ignores < > & for filter matching only', () {
      expect(topicLoose('Q&A'), 'qa');
      expect(topicLoose('QA'), 'qa');
      expect(topicLoose('<b>News</b>'), 'bnews/b');
    });

    test('hex topic IDs round-trip arbitrary UTF-8 keys including markup', () {
      for (final key in ['q&a', 'strasse', '<>', 'taxes 2026']) {
        final hex = topicKeyToHex(key);
        expect(topicHexToKey(hex), key);
      }
      expect(topicHexToKey(''), isNull);
      expect(topicHexToKey('zz'), isNull);
      expect(topicHexToKey('abc'), isNull);
    });

    test('TopicKeyCache caches hits and enforces capacity bound (Known Low #5)', () {
      final cache = TopicKeyCache(capacity: 3);
      expect(cache.exact('Website'), 'website');
      expect(cache.exact('Taxes'), 'taxes');
      expect(cache.exact('Q&A'), 'q&a');
      expect(cache.exactLength, 3);
      // Touch Website so Taxes becomes least-recently used.
      expect(cache.exact('Website'), 'website');
      expect(cache.exact('Garden'), 'garden');
      expect(cache.exactLength, 3);
      expect(cache.loose('Q&A'), 'qa');
      expect(cache.looseLength, 1);
    });
  });

  group('Agent aliases and labels', () {
    test('agentKey matches known agents in priority order', () {
      expect(agentKey('antigravity-client'), 'agy');
      expect(agentKey('Antigravity (agy)'), 'agy');
      expect(agentKey('claude-code'), 'claude');
      expect(agentKey('gemini-cli-mcp-client'), 'gemini');
      expect(agentKey('OpenCode'), 'opencode');
      expect(agentKey('GitHub Copilot CLI'), 'copilot');
      expect(agentKey('lms'), 'lmstudio');
      expect(agentKey('codex-mcp-client'), 'codex');
      expect(agentKey('goose'), 'goose');
      expect(agentKey('pi'), 'pi');
      expect(agentKey('pi-coding-agent'), 'pi');
      expect(agentKey('Oh My Pi'), isNull);
      expect(agentKey('Raspberry Pi'), isNull);
      expect(agentKey('agyle'), isNull);
      expect(agentKey('helms'), isNull);
      expect(agentKey('api'), isNull);
      expect(agentKey('unknown'), isNull);
    });

    test('agentLabel turns raw client names into readable names', () {
      expect(agentLabel('claude-code'), 'Claude Code');
      expect(agentLabel('antigravity-client'), 'Antigravity');
      expect(agentLabel('Antigravity (agy)'), 'Antigravity');
      expect(agentLabel('gemini-cli-mcp-client'), 'Gemini CLI');
      expect(agentLabel('codex-mcp-client'), 'Codex');
      expect(agentLabel('lm-studio'), 'LM Studio');
      expect(agentLabel('pi'), 'Pi');
      expect(agentLabel('pi-coding-agent'), 'Pi');
      expect(agentLabel('Claude Desktop'), 'Claude Desktop');
      expect(agentLabel('Custom Agent'), 'Custom Agent');
    });
  });
}
