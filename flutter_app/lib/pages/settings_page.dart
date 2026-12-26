import 'package:flutter/material.dart';
import 'package:maprisma_ui/settings.dart';
import 'package:maprisma_ui/skin.dart';
import 'package:maprisma_ui/update.dart';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

import '../app_state.dart';
import '../i18n.dart';
import '../window.dart';
import '../widgets/group_visuals.dart';
import '../widgets/impact_dialogs.dart';
import 'topic_groups_section.dart';

/// Settings page built with `maprisma_ui` COSMIC-style settings primitives.
///
/// Covers:
/// - Language (System + 8 languages)
/// - Keep history (30, 90, 365 days, Forever)
/// - Topics (Recorded switch per topic keyed by UTF-8 hex ID + two-step "Also delete its N tasks…")
/// - Assistants may read the history (opt-in, off by default, asks once more before turning on,
///   updated Known Low #2 hint)
/// - Clear all history (two-step confirm; finished works only)
class MonitorSettingsPage extends StatefulWidget {
  const MonitorSettingsPage({super.key, required this.state, this.updater});

  final AppState state;
  final Updater? updater;

  @override
  State<MonitorSettingsPage> createState() => _MonitorSettingsPageState();
}

class _MonitorSettingsPageState extends State<MonitorSettingsPage> {
  final GlobalKey _generalKey = GlobalKey();
  final GlobalKey _privacyKey = GlobalKey();
  final GlobalKey _topicsKey = GlobalKey();
  final GlobalKey _updatesKey = GlobalKey();
  final TextEditingController _topicFilterCtrl = TextEditingController();
  String _topicQuery = '';

  @override
  void dispose() {
    _topicFilterCtrl.dispose();
    super.dispose();
  }

  void _scrollTo(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: 0.05,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final updater = widget.updater;
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final configBlocked = state.settingsProblem != null;

    final langChoices = <(String, String)>[
      ('auto', i18n.tr('languageSystem')),
      for (final code in supportedLanguageCodes)
        (code, languageNativeNames[code] ?? code),
    ];

    final retentionChoices = <(int?, String)>[
      (30, i18n.trn('keepDays', 30)),
      (90, i18n.trn('keepDays', 90)),
      (365, i18n.trn('keepDays', 365)),
      (null, i18n.tr('keepForever')),
    ];

    final tokenAgentEntries = <(String, String)>[];
    final seenAgentIds = <String>{};
    if (state.agents.isNotEmpty) {
      for (final a in state.agents) {
        final id = a['id']?.toString() ?? '';
        if (id.isEmpty || !seenAgentIds.add(id)) continue;
        tokenAgentEntries.add((id, (a['label'] ?? agentLabel(id) ?? id).toString()));
      }
    } else {
      for (final id in connectAgentIds) {
        if (!seenAgentIds.add(id)) continue;
        tokenAgentEntries.add((id, agentLabel(id) ?? id));
      }
    }
    for (final id in state.tokenCollection.keys) {
      if (!seenAgentIds.add(id)) continue;
      tokenAgentEntries.add((id, agentLabel(id) ?? id));
    }

    final topicQ = _topicQuery.trim().toLowerCase();
    final filteredTopics = topicQ.isEmpty
        ? state.topics
        : state.topics
            .where((t) => t.topic.toLowerCase().contains(topicQ))
            .toList();

    return SettingsPage(
      title: i18n.tr('settings'),
      actions: [
        TextButton.icon(
          onPressed: state.goBack,
          icon: const Icon(Icons.arrow_back, size: 16),
          label: Text('${i18n.tr('back')} · ⌫'),
        ),
      ],
      children: [
        if (state.settingsProblem != null)
          Card(
            color: scheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                state.settingsProblem!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          ),
        if (state.settingsMessage != null)
          Card(
            color: state.settingsError
                ? scheme.errorContainer
                : scheme.surfaceContainerHigh,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                state.settingsMessage!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: state.settingsError
                      ? scheme.onErrorContainer
                      : scheme.onSurface,
                ),
              ),
            ),
          ),
        Wrap(
          key: const ValueKey('settings-anchors'),
          spacing: 8,
          runSpacing: 6,
          children: [
            ActionChip(
              key: const ValueKey('settings-anchor-general'),
              label: Text(i18n.tr('settingsAnchorGeneral')),
              visualDensity: VisualDensity.compact,
              onPressed: () => _scrollTo(_generalKey),
            ),
            ActionChip(
              key: const ValueKey('settings-anchor-privacy'),
              label: Text(i18n.tr('settingsAnchorPrivacy')),
              visualDensity: VisualDensity.compact,
              onPressed: () => _scrollTo(_privacyKey),
            ),
            ActionChip(
              key: const ValueKey('settings-anchor-topics'),
              label: Text(i18n.tr('settingsAnchorTopics')),
              visualDensity: VisualDensity.compact,
              onPressed: () => _scrollTo(_topicsKey),
            ),
            if (updater != null)
              ActionChip(
                key: const ValueKey('settings-anchor-updates'),
                label: Text(i18n.tr('settingsAnchorUpdates')),
                visualDensity: VisualDensity.compact,
                onPressed: () => _scrollTo(_updatesKey),
              ),
          ],
        ),
        // General: Language, Experience mode, & F12 screenshot shortcut (off by default)
        KeyedSubtree(
          key: _generalKey,
          child: SettingsSection(
          title: i18n.tr('generalSection'),
          children: [
            SettingsChoice<String>(
              title: i18n.tr('language'),
              description: i18n.tr('languageHint'),
              value: i18n.languageSetting,
              choices: langChoices,
              onChanged: state.setLanguage,
            ),
            SettingsChoice<String>(
              key: const ValueKey('settings-experience-mode'),
              title: i18n.tr('setMode'),
              description: state.isDeveloperMode
                  ? i18n.tr('modeDeveloperHint')
                  : i18n.tr('modeEverydayHint'),
              value: state.experienceMode,
              choices: [
                ('everyday', i18n.tr('modeEveryday')),
                ('developer', i18n.tr('modeDeveloper')),
              ],
              onChanged: configBlocked ? null : state.setExperienceMode,
            ),
            SettingsChoice<String>(
              key: const ValueKey('settings-skin'),
              title: i18n.tr('appSkin'),
              description: i18n.tr('appSkinHint'),
              value: state.skinSetting,
              choices: [
                for (final s in perAppSkins) (s, skinLabel(s, i18n.tr)),
              ],
              swatch: (s) => skinStyle(s)?.accent,
              onChanged: state.setSkin,
            ),
            SettingsToggle(
              key: const ValueKey('settings-screenshot-key'),
              title: i18n.tr('shotKey'),
              description: i18n.tr('shotKeyHint', [appDisplayName]),
              value: state.screenshotKey,
              onChanged: state.setScreenshotKey,
            ),
          ],
        ),
        ),
        // History & data: Keep history, Assistants may read the history, Clear all
        KeyedSubtree(
          key: _privacyKey,
          child: SettingsSection(
          title: i18n.tr('historySection'),
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsChoice<int?>(
                  title: i18n.tr('keepHistory'),
                  description: i18n.tr('keepHint'),
                  value: retentionChoices.any((c) => c.$1 == state.retentionDays)
                      ? state.retentionDays
                      : 365,
                  choices: retentionChoices,
                  onChanged: configBlocked ? null : state.setRetention,
                ),
                if (state.confirmRetention)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Card(
                      color: scheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              i18n.trn(
                                'retentionConfirmN',
                                state.pendingRetentionPruneCount,
                              ),
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: scheme.onErrorContainer,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                FilledButton(
                                  key: const ValueKey('confirm-retention-btn'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: scheme.error,
                                    foregroundColor: scheme.onError,
                                  ),
                                  onPressed: state.confirmSetRetention,
                                  child: Text(i18n.tr('retentionConfirmBtn')),
                                ),
                                const SizedBox(width: 8),
                                TextButton(
                                  onPressed: () {
                                    state.clearConfirmPrompts();
                                    state.refreshAll();
                                  },
                                  child: Text(i18n.tr('closeCard')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsToggle(
                  title: i18n.tr('readHistoryTitle'),
                  description: i18n.tr('readHistoryHint'),
                  value: state.allowAgentsReadHistory,
                  onChanged: configBlocked ? null : state.toggleReadHistory,
                ),
                if (state.confirmReadHistory)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Card(
                      color: scheme.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              i18n.tr('readHistoryConfirmHint'),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                FilledButton(
                                  key: const ValueKey('confirm-read-history-btn'),
                                  onPressed: state.confirmEnableReadHistory,
                                  child: Text(i18n.tr('readHistoryReally')),
                                ),
                                const SizedBox(width: 8),
                                TextButton(
                                  onPressed: () {
                                    state.clearConfirmPrompts();
                                    state.refreshAll();
                                  },
                                  child: Text(i18n.tr('closeCard')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (state.isDeveloperMode) ...[
              SettingsToggle(
                key: const ValueKey('settings-impact-toggle'),
                title: i18n.tr('impactToggleTitle'),
                description: i18n.tr('impactToggleHint'),
                value: state.impactEstimatesOn,
                onChanged: configBlocked ? null : state.setImpactEstimatesOn,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${state.impactFactors.version} (${state.impactFactorsCustom ? i18n.tr('impactCustomBadge') : i18n.tr('impactDefaultBadge')})',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('settings-impact-sources-btn'),
                      onPressed: () => openImpactSourcesDialog(context, state),
                      icon: const Icon(Icons.menu_book_outlined, size: 15),
                      label: Text(i18n.tr('impactSourcesBtn')),
                    ),
                  ],
                ),
              ),
            ],
            SettingsItem(
              title: i18n.tr('clearAll'),
              description: state.confirmClearAll
                  ? i18n.tr('clearConfirmHint')
                  : i18n.tr('clearHint'),
              trailing: FilledButton.tonal(
                key: const ValueKey('clear-all-btn'),
                style: state.confirmClearAll
                    ? FilledButton.styleFrom(
                        backgroundColor: scheme.errorContainer,
                        foregroundColor: scheme.onErrorContainer,
                      )
                    : null,
                onPressed: state.requestOrConfirmClearAll,
                child: Text(
                  state.confirmClearAll
                      ? i18n.tr('clearReally')
                      : i18n.tr('clearAll'),
                ),
              ),
            ),
          ],
        ),
        ),
        // Per-agent token & cost collection toggles
        SettingsSection(
          title: i18n.tr('tokenCollectionSection'),
          note: i18n.tr('tokenCollectionSectionHint'),
          children: [
            for (final entry in tokenAgentEntries)
              SettingsToggle(
                key: ValueKey('settings-token-collection-${entry.$1}'),
                title: entry.$2,
                description: i18n.tr('tokenCollectionAgentHint'),
                value: state.isTokenCollectionEnabledFor(entry.$1),
                onChanged: configBlocked
                    ? null
                    : (enabled) => state.setTokenCollection(
                        entry.$1,
                        enabled: enabled,
                      ),
              ),
          ],
        ),
        // Topics: per-topic Recorded switch (hex ID) + optional two-step delete
        KeyedSubtree(
          key: _topicsKey,
          child: SettingsSection(
            title: i18n.tr('topicsTitle'),
            note: state.topicMessage ?? i18n.tr('topicsHint'),
            children: [
              if (state.topics.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 6),
                  child: TextField(
                    key: const ValueKey('settings-topics-search'),
                    controller: _topicFilterCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 16),
                      hintText: i18n.tr('topicsSearchHint'),
                      border: const OutlineInputBorder(),
                      suffixIcon: _topicQuery.isEmpty
                          ? null
                          : IconButton(
                              key: const ValueKey('settings-topics-search-clear'),
                              tooltip: i18n.tr('searchClear'),
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () {
                                _topicFilterCtrl.clear();
                                setState(() => _topicQuery = '');
                              },
                            ),
                    ),
                    onChanged: (v) => setState(() => _topicQuery = v),
                  ),
                ),
              if (state.topics.isEmpty)
                SettingsItem(
                  title: i18n.tr('topicsEmpty'),
                )
              else if (filteredTopics.isEmpty)
                SettingsItem(
                  title: i18n.tr('topicsNoMatch'),
                )
              else
                for (final row in filteredTopics)
                  _TopicRowItem(
                    row: row,
                    state: state,
                    disabled: configBlocked,
                  ),
            ],
          ),
        ),
        // Topic groups (task 07)
        TopicGroupsSection(state: state, disabled: configBlocked),
        WindowsTraySettingsSection(
          language: i18n.effectiveLanguage,
          appTitle: 'Maprisma AI Journal',
        ),
        if (updater != null)
          KeyedSubtree(
            key: _updatesKey,
            child: UpdateSettingsSection(
              updater: updater,
              language: i18n.effectiveLanguage,
            ),
          ),
      ],
    );
  }
}

class _TopicRowItem extends StatelessWidget {
  const _TopicRowItem({
    required this.row,
    required this.state,
    required this.disabled,
  });

  final TopicRow row;
  final AppState state;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final confirmingDelete = state.confirmDeleteTopicHex == row.id;
    final subtitle = row.works > 0
        ? '${i18n.trn('worksN', row.works)} · ${row.muted ? i18n.tr('topicNotRecorded') : i18n.tr('topicRecorded')}'
        : (row.muted ? i18n.tr('topicNotRecorded') : i18n.tr('topicRecorded'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsItem(
          title: row.topic,
          description: subtitle,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Switch(
                key: ValueKey('topic-switch-${row.id}'),
                value: !row.muted,
                onChanged: disabled
                    ? null
                    : (recorded) =>
                        state.setTopicRecordedByHex(row.id, recorded: recorded),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Row(
            children: [
              Text(
                '${i18n.tr('groupPicker')}:',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: _TopicGroupPicker(row: row, state: state, disabled: disabled),
              ),
            ],
          ),
        ),
        if (row.muted && row.works > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (confirmingDelete) ...[
                  Text(
                    i18n.tr('topicDeleteHint'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                OutlinedButton(
                  key: ValueKey('topic-delete-${row.id}'),
                  style: confirmingDelete
                      ? OutlinedButton.styleFrom(
                          foregroundColor: scheme.error,
                          side: BorderSide(color: scheme.error),
                        )
                      : null,
                  onPressed: () => state.requestOrConfirmDeleteTopicByHex(row.id),
                  child: Text(
                    confirmingDelete
                        ? i18n.trn('topicDeleteReally', row.works)
                        : i18n.trn('topicDeleteN', row.works),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Group picker of a Topics row: "Automatic (group by rules)" or a pinned group.
class _TopicGroupPicker extends StatelessWidget {
  const _TopicGroupPicker({
    required this.row,
    required this.state,
    required this.disabled,
  });

  final TopicRow row;
  final AppState state;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final groups = state.topicGroups;
    final pinned = groups.pinnedGroupOf(row.key);
    // What the rules alone give for this topic (title/agent rules aside).
    final auto = TopicGroups(
      groups.groups
          .map((g) => TopicGroup(id: g.id, rules: g.rules))
          .toList(),
    ).groupOf(topic: row.key);
    return Tooltip(
      message: i18n.tr('groupPickerTip'),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: ValueKey('topic-group-${row.id}'),
          value: pinned ?? '',
          isDense: true,
          isExpanded: true,
          items: [
            DropdownMenuItem<String>(
              value: '',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GroupDot(color: Color(state.groupColorValue(auto))),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      i18n.tr('groupAuto', [state.groupName(auto)]),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            for (final id in groups.ids)
              DropdownMenuItem<String>(
                value: id,
                child: GroupLabel(state: state, id: id),
              ),
          ],
          onChanged: disabled
              ? null
              : (v) => state.pinTopicToGroup(row.topic, (v == null || v.isEmpty) ? null : v),
        ),
      ),
    );
  }
}
