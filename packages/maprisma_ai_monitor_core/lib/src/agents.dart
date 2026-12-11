/// Known AI agents, MCP client-name normalization, and payment types.
///
/// Mirrors `AGENT_ALIASES`, `CLIENT_LABELS`, `LABEL_PATTERNS`, and
/// `BILLING_TYPES` in `omarchy-ai-monitor/scripts/store.py` and `Model.js`.
library;

/// Supported payment types stored in `config.json["billing"]` and `works.billing`.
const List<String> billingTypes = <String>[
  'subscription',
  'per_use',
  'local',
  'free',
];

/// Agent alias table in matching priority order (Antigravity before Gemini).
final List<({String id, RegExp pattern})> agentAliases =
    List<({String id, RegExp pattern})>.unmodifiable([
      (id: 'agy', pattern: RegExp(r'antigravity|(^|[^a-z])agy([^a-z]|$)', caseSensitive: false)),
      (id: 'claude', pattern: RegExp(r'claude', caseSensitive: false)),
      (id: 'gemini', pattern: RegExp(r'gemini', caseSensitive: false)),
      (id: 'opencode', pattern: RegExp(r'open.?code', caseSensitive: false)),
      (id: 'copilot', pattern: RegExp(r'copilot', caseSensitive: false)),
      (id: 'lmstudio', pattern: RegExp(r'lm.?studio|(^|[^a-z])lms([^a-z]|$)', caseSensitive: false)),
      (id: 'codex', pattern: RegExp(r'codex', caseSensitive: false)),
      (id: 'goose', pattern: RegExp(r'goose', caseSensitive: false)),
      (id: 'pi', pattern: RegExp(r'^pi(?:[\s_-]+(?:coding[\s_-]*)?agent)?$', caseSensitive: false)),
    ]);

/// Exact MCP `clientInfo.name` values mapped to user-facing agent labels.
const Map<String, String> clientLabels = <String, String>{
  'claude-code': 'Claude Code',
  'codex-mcp-client': 'Codex',
  'antigravity-client': 'Antigravity',
  'gemini-cli-mcp-client': 'Gemini CLI',
  'opencode': 'OpenCode',
  'lmstudio': 'LM Studio',
  'lm-studio': 'LM Studio',
  'goose': 'Goose',
  'pi': 'Pi',
  'pi-coding-agent': 'Pi',
};

/// Patterns unifying agent self-reported names (e.g. `"Antigravity (agy)"`) to
/// one readable label per known agent.
final List<({String label, RegExp pattern})> labelPatterns =
    List<({String label, RegExp pattern})>.unmodifiable([
      (label: 'Antigravity', pattern: RegExp(r'antigravity|(^|[^a-z])agy([^a-z]|$)', caseSensitive: false)),
      (label: 'Claude Code', pattern: RegExp(r'claude[\s_-]*code', caseSensitive: false)),
      (label: 'Gemini CLI', pattern: RegExp(r'gemini[\s_-]*cli', caseSensitive: false)),
      (label: 'OpenCode', pattern: RegExp(r'^open[\s_-]?code\b', caseSensitive: false)),
      (label: 'Copilot CLI', pattern: RegExp(r'copilot[\s_-]*cli', caseSensitive: false)),
      (label: 'LM Studio', pattern: RegExp(r'lm[\s_-]?studio', caseSensitive: false)),
      (label: 'Codex', pattern: RegExp(r'codex', caseSensitive: false)),
      (label: 'Goose', pattern: RegExp(r'^goose\b', caseSensitive: false)),
      (label: 'Pi', pattern: RegExp(r'^pi(?:[\s_-]+(?:coding[\s_-]*)?agent)?$', caseSensitive: false)),
    ]);

/// Built-in agent IDs for `config.json["billing"]`.
final List<String> billingAgentIds = List<String>.unmodifiable(
  agentAliases.map((entry) => entry.id),
);

final RegExp _dynamicAgentIdRe = RegExp(r'^[a-z0-9][a-z0-9_-]{0,39}$');

/// Whether [id] is a safe normalized agent identifier (built-in or dynamic).
bool isValidAgentId(String id) => _dynamicAgentIdRe.hasMatch(id);

/// Normalize a raw agent display or MCP client name into a lowercase slug, or `null`.
String? normalizeAgentSlug(Object? name) {
  if (name is! String) return null;
  final trimmed = name.trim();
  if (trimmed.isEmpty) return null;
  final cut = trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
  final slug = cut
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (!isValidAgentId(slug)) return null;
  return slug;
}

/// Map an agent or MCP client name to its `connect` agent id (`"claude"`, `"agy"`, …)
/// or `null` when unknown.
String? agentKey(Object? name) {
  if (name is! String || name.trim().isEmpty) return null;
  final trimmed = name.trim();
  final text = trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed;
  final lower = text.toLowerCase();
  for (final entry in agentAliases) {
    if (lower == entry.id || entry.pattern.hasMatch(text)) {
      return entry.id;
    }
  }
  return null;
}

/// Human-readable agent name for a known agent or MCP client name; unknown names
/// are returned unchanged.
String? agentLabel(Object? name) {
  if (name is! String) return null;
  if (name.trim().isEmpty) return name;
  final exact = clientLabels[name.trim().toLowerCase()];
  if (exact != null) return exact;
  for (final entry in labelPatterns) {
    if (entry.pattern.hasMatch(name)) return entry.label;
  }
  return name;
}
