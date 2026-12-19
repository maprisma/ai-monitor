import 'package:flutter/material.dart';
import 'package:maprisma_ui/settings.dart';

import '../app_state.dart';
import '../window.dart';

/// Built-in 8-language Help page for non-technical users: 3-step start,
/// what is recorded, privacy/topics/read-back, numbers/billing, pages,
/// topic groups & custom reporting, manual agents, disconnecting & Undo,
/// and troubleshooting.
class MonitorHelpPage extends StatelessWidget {
  const MonitorHelpPage({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    return SettingsPage(
      title: i18n.tr('help'),
      actions: [
        TextButton.icon(
          onPressed: state.goBack,
          icon: const Icon(Icons.arrow_back, size: 16),
          label: Text('${i18n.tr('back')} · ⌫'),
        ),
      ],
      children: [
        _HelpCard(
          title: appDisplayName,
          paragraphs: [i18n.tr('welcomeBody')],
        ),
        _HelpCard(
          title: i18n.tr('helpWhatTitle'),
          paragraphs: [i18n.tr('helpWhat1'), i18n.tr('helpWhat2')],
        ),
        _HelpCard(
          title: i18n.tr('helpStartTitle'),
          paragraphs: [
            '1. ${i18n.tr('helpStart1')}',
            '2. ${i18n.tr('helpStart2')}',
            '3. ${i18n.tr('helpStart3')}',
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpRecordTitle'),
          paragraphs: [
            i18n.tr('helpRecordYes'),
            i18n.tr('helpRecordNo'),
            i18n.tr('helpRecordSecrets'),
            i18n.tr('helpRecordWhere', [state.resolvedDataDir]),
            i18n.tr('helpRecordKeep'),
            i18n.tr('helpTopics'),
            i18n.tr('helpReadBack'),
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpNumbersTitle'),
          paragraphs: [
            i18n.tr('helpNumbers1'),
            i18n.tr('helpNumbers2'),
            i18n.tr('helpNumbers3'),
            i18n.tr('helpNumbers4'),
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpTokensTitle'),
          paragraphs: [
            i18n.tr('helpTokensHow'),
            i18n.tr('helpTokensControl'),
            i18n.tr('helpTokensLimits'),
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpReadTitle'),
          paragraphs: [
            i18n.tr('helpReadMap'),
            i18n.tr('helpReadToday'),
            i18n.tr('helpReadHistory'),
            i18n.tr('helpReadStats'),
            'Analyze: read-only overview of your Rules, Skills, and MCP tools, estimated startup context per installed assistant, and health tips. Click any card to inspect its headings or details.',
            i18n.tr('helpKeys'),
          ],
        ),
        const _HelpCard(
          title: 'Analyze: covered agents & what is scanned',
          paragraphs: [
            'Analyze inspects your assistant setup read-only (never runs skill scripts or starts MCP servers; env values, HTTP headers, and URL credentials are excluded from the summary). Symlinks to user-owned files on data drives are followed; system paths are skipped.',
            '• Claude Code — Rules (~/.claude/CLAUDE.md), Skills (~/.agents/skills, ~/.claude/skills), MCPs (~/.claude.json, JSON).',
            '• Antigravity — Rules (~/.gemini/GEMINI.md), Skills (~/.agents/skills, ~/.gemini/config/skills, ~/.gemini/antigravity-cli/skills), MCPs (~/.gemini/config/mcp_config.json, JSON).',
            '• Gemini CLI — Rules (~/.gemini/GEMINI.md), Skills (~/.agents/skills, ~/.gemini/skills), MCPs (~/.gemini/settings.json, JSON).',
            '• Pi — Rules (~/.pi/agent/AGENTS.md), Skills (~/.agents/skills, ~/.pi/agent/skills), MCPs (~/.pi/agent/mcp.json, JSON).',
            '• Codex — Rules (~/.codex/AGENTS.md), Skills (~/.agents/skills, ~/.codex/skills), MCPs (~/.codex/config.toml, TOML).',
            '• OpenCode — Rules (~/.config/opencode/AGENTS.md), Skills (~/.agents/skills, ~/.config/opencode/skills), MCPs (~/.config/opencode/opencode.json, JSON).',
            '• Copilot CLI — Rules (~/.copilot/copilot-instructions.md), Skills (~/.agents/skills, ~/.copilot/skills), MCPs (~/.copilot/mcp-config.json, JSON).',
            '• LM Studio — Skills (~/.agents/skills), MCPs (~/.lmstudio/mcp.json, JSON). No global rule file.',
            '• Cursor & Windsurf — Skills (~/.cursor/skills, ~/.codeium/windsurf/skills), MCPs (~/.cursor/mcp.json, ~/.codeium/windsurf/mcp_config.json, JSON). No global rule file.',
            '• Goose — Rules (~/.config/goose/.goosehints), Skills (~/.agents/skills, ~/.config/goose/skills), MCPs (~/.config/goose/config.yaml, YAML extensions; built-in non-MCP extensions are skipped).',
            '• Maprisma add-on agents (agent-*/agent.toml) — Rules (<data>/AGENTS.md), Skills (<data>/skills), and JSON, TOML, or YAML MCP configs.',
            'Not scanned and why: symlinks into system directories or files owned by other users (security), disabled MCP entries, and files exceeding size caps (256 KiB rules/skills, 1 MiB configs, 8 MiB ~/.claude.json).',
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpGroupsTitle'),
          paragraphs: [
            i18n.tr('helpGroupsWhat'),
            i18n.tr('helpGroupsManage'),
            i18n.tr('helpGroupsSort'),
            i18n.tr('helpGroupsStats'),
            i18n.tr('helpGroupsExport'),
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpManualTitle'),
          paragraphs: [i18n.tr('helpManual1'), i18n.tr('helpManual2')],
        ),
        _HelpCard(
          title: i18n.tr('helpOffTitle'),
          paragraphs: [
            i18n.tr('helpOff1'),
            i18n.tr('helpOff2'),
            i18n.tr('helpOff3'),
          ],
        ),
        _HelpCard(
          title: i18n.tr('helpTroubleTitle'),
          paragraphs: [
            i18n.tr('helpTrouble1'),
            i18n.tr('helpTrouble2'),
            i18n.tr('helpTrouble6'),
            i18n.tr('helpTrouble3'),
            i18n.tr('helpTrouble4'),
            i18n.tr('helpTrouble5'),
          ],
        ),
      ],
    );
  }
}

class _HelpCard extends StatelessWidget {
  const _HelpCard({required this.title, required this.paragraphs});

  final String title;
  final List<String> paragraphs;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SettingsSection(
      title: title,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < paragraphs.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                Text(
                  paragraphs[i],
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                    height: 1.4,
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
