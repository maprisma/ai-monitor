import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../i18n.dart';
import '../theme.dart';

/// Read-only setup analyzer page: Rules, Skills, MCP tools, Startup Context
/// Weight per assistant, Health Tips, and a gentle pointer to AI Agents Map.
class AnalyzePage extends StatefulWidget {
  const AnalyzePage({super.key, required this.state});

  final AppState state;

  @override
  State<AnalyzePage> createState() => _AnalyzePageState();
}

class _AnalyzePageState extends State<AnalyzePage> {
  final Set<String> _expanded = <String>{};

  void _toggle(String key) {
    setState(() {
      if (!_expanded.add(key)) _expanded.remove(key);
    });
  }

  Color _levelColor(BuildContext context, String level) {
    final marks = markColorsOf(context);
    final scheme = Theme.of(context).colorScheme;
    return switch (level) {
      'heavy' => scheme.error,
      'moderate' => marks.warn,
      _ => marks.running,
    };
  }

  String _levelLabel(AiMonitorI18n i18n, String level) => switch (level) {
    'heavy' => i18n.tr('analyzeLevelHeavy'),
    'moderate' => i18n.tr('analyzeLevelModerate'),
    _ => i18n.tr('analyzeLevelLight'),
  };

  String _tipHeadline(AiMonitorI18n i18n, HealthTip tip) => switch (tip.code) {
    'missing_mcp' => i18n.trn('analyzeTipMissingMcp', tip.count),
    'large_rules' => i18n.trn('analyzeTipLargeRules', tip.count),
    'long_skill_desc' => i18n.trn('analyzeTipLongSkill', tip.count),
    'duplicate_skills' => i18n.trn('analyzeTipDupSkills', tip.count),
    'heavy_startup' => i18n.trn('analyzeTipHeavy', tip.count),
    _ => tip.code,
  };

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final i18n = state.i18n;
    final dev = state.isDeveloperMode;
    final scheme = Theme.of(context).colorScheme;
    final marks = markColorsOf(context);
    final mono = monoFontOf(context);
    final analysis = state.analysis ?? const SetupAnalysis.empty();
    final totals = analysis.totals;

    return SingleChildScrollView(
      key: const ValueKey('analyze-scroll'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: intro + Refresh scan button
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  i18n.tr('analyzeIntro'),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonalIcon(
                key: const ValueKey('analyze-refresh-btn'),
                onPressed: state.refreshAnalysis,
                icon: const Icon(Icons.refresh, size: 16),
                label: Text(i18n.tr('analyzeRefresh')),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // 3-chip plain-language legend (Rules / Skills / MCP tools)
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 620;
              final cards = [
                _LegendCard(
                  icon: Icons.rule_folder_outlined,
                  title: i18n.tr('analyzeRulesTitle'),
                  subtitle: i18n.tr('analyzeRulesWhat'),
                  count: totals.rules,
                ),
                _LegendCard(
                  icon: Icons.auto_awesome_outlined,
                  title: i18n.tr('analyzeSkillsTitle'),
                  subtitle: i18n.tr('analyzeSkillsWhat'),
                  count: totals.skills,
                ),
                _LegendCard(
                  icon: Icons.extension_outlined,
                  title: i18n.tr('analyzeMcpsTitle'),
                  subtitle: i18n.tr('analyzeMcpsWhat'),
                  count: totals.mcps,
                ),
              ];
              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(width: 10),
                      Expanded(child: cards[i]),
                    ],
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    cards[i],
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 16),

          if (analysis.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  i18n.tr('analyzeEmpty'),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          else ...[
            // Health tips card
            if (analysis.tips.isNotEmpty) ...[
              _SectionTitle(i18n.tr('analyzeTipsTitle')),
              const SizedBox(height: 8),
              Card(
                key: const ValueKey('analyze-tips-card'),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < analysis.tips.length; i++) ...[
                        if (i > 0) const Divider(height: 18),
                        _TipRow(
                          tip: analysis.tips[i],
                          headline: _tipHeadline(i18n, analysis.tips[i]),
                          warnColor: marks.warn,
                          infoColor: scheme.primary,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Startup context per assistant
            if (analysis.assistants.isNotEmpty) ...[
              _SectionTitle(i18n.tr('analyzeWeightTitle')),
              const SizedBox(height: 4),
              Text(
                i18n.tr('analyzeWeightNote'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              for (final a in analysis.assistants) ...[
                _AssistantWeightCard(
                  assistant: a,
                  i18n: i18n,
                  developerMode: dev,
                  levelColor: _levelColor(context, a.level),
                  levelLabel: _levelLabel(i18n, a.level),
                ),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 8),
            ],

            // Rules section
            if (analysis.rules.isNotEmpty) ...[
              _SectionTitle(
                '${i18n.tr('analyzeRulesTitle')} (${analysis.rules.length})',
              ),
              const SizedBox(height: 8),
              for (final r in analysis.rules) ...[
                _RuleCard(
                  rule: r,
                  i18n: i18n,
                  developerMode: dev,
                  mono: mono,
                  expanded: _expanded.contains('rule:${r.id}'),
                  onToggle: () => _toggle('rule:${r.id}'),
                  levelColor: _levelColor(context, r.level),
                  levelLabel: _levelLabel(i18n, r.level),
                ),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 8),
            ],

            // Skills section
            if (analysis.skills.isNotEmpty) ...[
              _SectionTitle(
                '${i18n.tr('analyzeSkillsTitle')} (${analysis.skills.length})',
              ),
              const SizedBox(height: 8),
              for (final s in analysis.skills) ...[
                _SkillCard(
                  skill: s,
                  i18n: i18n,
                  developerMode: dev,
                  mono: mono,
                  expanded: _expanded.contains('skill:${s.id}:${s.path}'),
                  onToggle: () => _toggle('skill:${s.id}:${s.path}'),
                  levelColor: _levelColor(context, s.level),
                  levelLabel: _levelLabel(i18n, s.level),
                ),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 8),
            ],

            // MCP tools section
            if (analysis.mcps.isNotEmpty) ...[
              _SectionTitle(
                '${i18n.tr('analyzeMcpsTitle')} (${analysis.mcps.length})',
              ),
              const SizedBox(height: 8),
              for (final m in analysis.mcps) ...[
                _McpCard(
                  mcp: m,
                  i18n: i18n,
                  developerMode: dev,
                  mono: mono,
                  expanded: _expanded.contains('mcp:${m.id}'),
                  onToggle: () => _toggle('mcp:${m.id}'),
                ),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 8),
            ],
          ],

          // Gentle footer hint pointing to AI Agents Map
          const SizedBox(height: 8),
          Container(
            key: const ValueKey('analyze-map-hint'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    i18n.tr('analyzeMapHint'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class _LegendCard extends StatelessWidget {
  const _LegendCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.count,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                _Badge(label: '$count', color: scheme.primary),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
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

class _TipRow extends StatelessWidget {
  const _TipRow({
    required this.tip,
    required this.headline,
    required this.warnColor,
    required this.infoColor,
  });

  final HealthTip tip;
  final String headline;
  final Color warnColor;
  final Color infoColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isWarn = tip.kind == 'warn';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          isWarn ? Icons.warning_amber_rounded : Icons.lightbulb_outline,
          size: 18,
          color: isWarn ? warnColor : infoColor,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                headline,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (tip.items.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  tip.items.join(', '),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _AssistantWeightCard extends StatelessWidget {
  const _AssistantWeightCard({
    required this.assistant,
    required this.i18n,
    required this.developerMode,
    required this.levelColor,
    required this.levelLabel,
  });

  final AssistantWeight assistant;
  final AiMonitorI18n i18n;
  final bool developerMode;
  final Color levelColor;
  final String levelLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fill = (assistant.totalAlwaysTokens / 16000.0).clamp(0.04, 1.0);
    return Card(
      key: ValueKey('analyze-assistant-${assistant.name}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    assistant.name,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (developerMode) ...[
                  Text(
                    '~${assistant.totalAlwaysTokens} tok',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                _Badge(label: levelLabel, color: levelColor),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fill,
                minHeight: 6,
                backgroundColor: scheme.surfaceContainerHighest,
                color: levelColor,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              developerMode
                  ? '${i18n.tr('analyzeRulesTitle')}: ~${assistant.rulesTokens} tok · '
                        '${i18n.tr('analyzeSkillsTitle')}: ${assistant.skillsCount} (~${assistant.skillsAlwaysTokens} tok) · '
                        '${i18n.tr('analyzeMcpsTitle')}: ${assistant.mcpCount} (~${assistant.mcpEstTokens} tok)'
                  : '${assistant.skillsCount} ${i18n.tr('analyzeSkillsTitle')} · '
                        '${assistant.mcpCount} ${i18n.tr('analyzeMcpsTitle')}',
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

class _RuleCard extends StatelessWidget {
  const _RuleCard({
    required this.rule,
    required this.i18n,
    required this.developerMode,
    required this.mono,
    required this.expanded,
    required this.onToggle,
    required this.levelColor,
    required this.levelLabel,
  });

  final RuleEntry rule;
  final AiMonitorI18n i18n;
  final bool developerMode;
  final String mono;
  final bool expanded;
  final VoidCallback onToggle;
  final Color levelColor;
  final String levelLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: ValueKey('analyze-rule-${rule.name}'),
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      rule.label,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    i18n.trn('analyzeLinesN', rule.lines),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _Badge(label: levelLabel, color: levelColor),
                  const SizedBox(width: 4),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final a in rule.agents) _Pill(a),
                  if (developerMode)
                    _Pill(i18n.tr('analyzeAlwaysTokens', [rule.alwaysTokens])),
                ],
              ),
              if (expanded) ...[
                const Divider(height: 18),
                if (developerMode) ...[
                  Text(
                    rule.path,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: mono,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                if (rule.headings.isNotEmpty) ...[
                  Text(
                    i18n.tr('analyzeInside'),
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final h in rule.headings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• $h',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SkillCard extends StatelessWidget {
  const _SkillCard({
    required this.skill,
    required this.i18n,
    required this.developerMode,
    required this.mono,
    required this.expanded,
    required this.onToggle,
    required this.levelColor,
    required this.levelLabel,
  });

  final SkillEntry skill;
  final AiMonitorI18n i18n;
  final bool developerMode;
  final String mono;
  final bool expanded;
  final VoidCallback onToggle;
  final Color levelColor;
  final String levelLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColorsOf(context);
    return Card(
      key: ValueKey('analyze-skill-${skill.name}'),
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      skill.name,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (skill.shadowed) ...[
                    _Badge(label: 'Duplicate', color: marks.warn),
                    const SizedBox(width: 6),
                  ],
                  _Badge(label: levelLabel, color: levelColor),
                  const SizedBox(width: 4),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              if (skill.description.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  skill.description,
                  maxLines: expanded ? null : 2,
                  overflow: expanded ? null : TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final a in skill.agents) _Pill(a),
                  if (developerMode) ...[
                    _Pill(i18n.tr('analyzeAlwaysTokens', [skill.alwaysTokens])),
                    if (skill.ondemandTokens > 0)
                      _Pill(
                        i18n.tr(
                          'analyzeOnDemandTokens',
                          [skill.ondemandTokens],
                        ),
                      ),
                  ],
                ],
              ),
              if (expanded) ...[
                const Divider(height: 18),
                if (developerMode) ...[
                  Text(
                    skill.path,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: mono,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                if (skill.extras.isNotEmpty) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [for (final e in skill.extras) _Pill(e)],
                  ),
                  const SizedBox(height: 6),
                ],
                if (skill.headings.isNotEmpty) ...[
                  Text(
                    i18n.tr('analyzeInside'),
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final h in skill.headings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• $h',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _McpCard extends StatelessWidget {
  const _McpCard({
    required this.mcp,
    required this.i18n,
    required this.developerMode,
    required this.mono,
    required this.expanded,
    required this.onToggle,
  });

  final McpEntry mcp;
  final AiMonitorI18n i18n;
  final bool developerMode;
  final String mono;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isRemote = mcp.transport == 'remote';
    final missing = mcp.commandFound == false;

    return Card(
      key: ValueKey('analyze-mcp-${mcp.id}'),
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      mcp.name,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (missing) ...[
                    _Badge(
                      label: i18n.tr('analyzeMcpMissing'),
                      color: scheme.error,
                    ),
                    const SizedBox(width: 6),
                  ],
                  _Badge(
                    label: i18n.tr(
                      isRemote ? 'analyzeMcpRemote' : 'analyzeMcpLocal',
                    ),
                    color: isRemote ? scheme.tertiary : scheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final a in mcp.agents) _Pill(a),
                  if (developerMode) _Pill('~${mcp.estTokens} tok'),
                ],
              ),
              if (expanded) ...[
                const Divider(height: 18),
                if (isRemote && mcp.remoteHost.isNotEmpty)
                  Text(
                    mcp.remoteHost,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: mono,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (!isRemote && mcp.command.isNotEmpty)
                  Text(
                    mcp.command,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: mono,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (mcp.envKeys.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    i18n.tr('analyzeMcpEnvKeys', [mcp.envKeys.join(', ')]),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
