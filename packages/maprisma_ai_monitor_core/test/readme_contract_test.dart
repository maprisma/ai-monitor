import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('README lists every field exposed by read opt-in (Known Low #1) and avoids banned claims', () {
    final repoRoot = p.normalize(p.join(Directory.current.path, '..', '..'));
    final readme = File(p.join(repoRoot, 'README.md')).readAsStringSync();

    // Known Low #1: README must explicitly document every field exposed by the read opt-in.
    for (final field in const [
      'title',
      'topic',
      'description',
      'summary',
      'highlights',
      'tags',
      'status',
      'outcome',
      'agent',
      'model',
      'client',
      'language',
      'started_at',
      'ended_at',
      'active_seconds',
      'input_tokens',
      'output_tokens',
      'cost_usd',
      'billing',
      'billing_plan',
    ]) {
      expect(readme, contains('`$field`'), reason: 'README missing read-opt-in field `$field`');
    }

    // Known Low #2: immediate effect for new tool lists.
    expect(readme, contains('counts immediately for new tool lists'));

    // Zero banned locality promises.
    expect(
      RegExp(r'\b(stays on this pc|local only|offline)\b', caseSensitive: false)
          .hasMatch(readme),
      isFalse,
    );
  });
}
