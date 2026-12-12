import 'package:flutter/material.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_ui/settings.dart';

import '../app_state.dart';
import '../widgets/group_visuals.dart';

/// Settings › Topic groups (task 07): list of groups with colour dot, symbol,
/// name and topic count; add / rename / colour / symbol / move / delete; pinned
/// topics and rules per group; "Reset to default grouping".
class TopicGroupsSection extends StatelessWidget {
  const TopicGroupsSection({super.key, required this.state, required this.disabled});

  final AppState state;
  final bool disabled;

  Future<void> _confirmReset(BuildContext context) async {
    final i18n = state.i18n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('groups-reset-dialog'),
        title: Text(i18n.tr('groupsResetTitle')),
        content: Text(i18n.tr('groupsResetText')),
        actions: [
          TextButton(
            key: const ValueKey('groups-reset-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(i18n.tr('cancel')),
          ),
          FilledButton(
            key: const ValueKey('groups-reset-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(i18n.tr('groupsResetConfirm')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final done = state.resetGroupsToDefault();
    if (done && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(i18n.tr('groupsResetDone')),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final groups = state.topicGroups.groups;
    // §8.3: groups from a newer version are used but only Reset may change them.
    final newer = state.topicGroups.newerVersion;
    final locked = disabled || newer;
    return SettingsSection(
      title: i18n.tr('topicGroupsTitle'),
      note: state.groupMessage ?? i18n.tr('topicGroupsHint'),
      children: [
        if (newer)
          Padding(
            key: const ValueKey('groups-newer-version'),
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
            child: Text(
              i18n.tr('groupsNewerVersion'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        for (var i = 0; i < groups.length; i++)
          _GroupItem(
            key: ValueKey('group-item-${groups[i].id}'),
            state: state,
            group: groups[i],
            first: i == 0,
            last: i == groups.length - 1,
            disabled: locked,
          ),
        SettingsItem(
          leading: GroupDot(color: Color(state.groupColorValue(uncategorisedGroupId))),
          title: i18n.tr('groupUncategorised'),
        ),
        _AddGroupRow(state: state, disabled: locked),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr('groupsResetText'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('settings-groups-reset'),
                onPressed: disabled ? null : () => _confirmReset(context),
                icon: const Icon(Icons.restart_alt, size: 16),
                label: Text(i18n.tr('groupsResetDefault')),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AddGroupRow extends StatefulWidget {
  const _AddGroupRow({required this.state, required this.disabled});

  final AppState state;
  final bool disabled;

  @override
  State<_AddGroupRow> createState() => _AddGroupRowState();
}

class _AddGroupRowState extends State<_AddGroupRow> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _add() {
    if (widget.state.addGroup(_name.text)) _name.clear();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.state.i18n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('group-add-name'),
              controller: _name,
              enabled: !widget.disabled,
              maxLength: groupNameMax,
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: i18n.tr('groupNewName'),
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _add(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            key: const ValueKey('group-add-btn'),
            onPressed: widget.disabled ? null : _add,
            child: Text(i18n.tr('groupAdd')),
          ),
        ],
      ),
    );
  }
}

class _GroupItem extends StatelessWidget {
  const _GroupItem({
    super.key,
    required this.state,
    required this.group,
    required this.first,
    required this.last,
    required this.disabled,
  });

  final AppState state;
  final TopicGroup group;
  final bool first;
  final bool last;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final i18n = state.i18n;
    final id = group.id;
    final color = Color(state.groupColorValue(id));
    final open = state.editingGroupId == id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsItem(
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GroupDot(color: color),
              const SizedBox(width: 8),
              Icon(groupIconData(state.groupIconName(id)), size: 18, color: color),
            ],
          ),
          title: state.groupName(id),
          description:
              '${i18n.trn('groupTopicsN', group.topics.length)} · ${i18n.trn('groupRulesN', group.rules.length)}',
          onTap: () => state.toggleGroupEditor(id),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: ValueKey('group-up-$id'),
                tooltip: i18n.tr('groupMoveUp'),
                icon: const Icon(Icons.arrow_upward, size: 18),
                onPressed: disabled || first ? null : () => state.moveGroup(id, -1),
              ),
              IconButton(
                key: ValueKey('group-down-$id'),
                tooltip: i18n.tr('groupMoveDown'),
                icon: const Icon(Icons.arrow_downward, size: 18),
                onPressed: disabled || last ? null : () => state.moveGroup(id, 1),
              ),
              IconButton(
                key: ValueKey('group-edit-$id'),
                icon: Icon(open ? Icons.expand_less : Icons.expand_more, size: 18),
                onPressed: () => state.toggleGroupEditor(id),
              ),
            ],
          ),
        ),
        if (open)
          _GroupEditor(
            key: ValueKey('group-editor-$id'),
            state: state,
            group: group,
            disabled: disabled,
          ),
      ],
    );
  }
}

class _GroupEditor extends StatefulWidget {
  const _GroupEditor({
    super.key,
    required this.state,
    required this.group,
    required this.disabled,
  });

  final AppState state;
  final TopicGroup group;
  final bool disabled;

  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  late final TextEditingController _name = TextEditingController(
    text: widget.state.groupName(widget.group.id),
  );
  final _ruleText = TextEditingController();
  String _field = 'topic';
  String _match = 'contains';
  String? _ruleError;
  int? _seenIndex;

  /// The rule being edited lives in [AppState] so Esc, removing a rule and a
  /// reload from disk can end or shift it (round 2, finding a / §8.15).
  int? get _editIndex => widget.state.editingGroupId == widget.group.id
      ? widget.state.editingRuleIndex
      : null;

  @override
  void initState() {
    super.initState();
    _seenIndex = _editIndex;
    // An editor that mounts in edit mode shows that rule (round 3, finding 1).
    final idx = _editIndex;
    final rules = widget.group.rules;
    if (idx != null && idx < rules.length) {
      _field = rules[idx].field;
      _match = rules[idx].match;
      _ruleText.text = rules[idx].text;
    }
    widget.state.addListener(_onState);
  }

  void _onState() {
    final idx = _editIndex;
    if (idx == _seenIndex) return;
    final ended = idx == null;
    _seenIndex = idx;
    if (ended && mounted) {
      // Edit mode ended (Cancel, Esc, rule removed): back to an empty "add" row.
      setState(() {
        _ruleText.clear();
        _field = 'topic';
        _match = 'contains';
        _ruleError = null;
      });
    }
  }

  void _startEdit(GroupRule rule, int index) {
    setState(() {
      _field = rule.field;
      _match = rule.match;
      _ruleText.text = rule.text;
      _ruleError = null;
    });
    _seenIndex = index;
    widget.state.startRuleEdit(widget.group.id, index);
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    _name.dispose();
    _ruleText.dispose();
    super.dispose();
  }

  String _fieldLabel(String f) => widget.state.i18n.tr(switch (f) {
    'title' => 'ruleFieldTitle',
    'agent' => 'ruleFieldAgent',
    _ => 'ruleFieldTopic',
  });

  String _matchLabel(String m) => widget.state.i18n.tr(switch (m) {
    'is' => 'ruleMatchIs',
    'regex' => 'ruleMatchRegex',
    _ => 'ruleMatchContains',
  });

  void _saveRule() {
    final err = widget.state.saveRule(
      widget.group.id,
      _field,
      _match,
      _ruleText.text,
      index: _editIndex,
    );
    setState(() {
      _ruleError = err;
      if (err == null) _ruleText.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final i18n = state.i18n;
    final scheme = Theme.of(context).colorScheme;
    final g = widget.group;
    final id = g.id;
    final confirmingDelete = state.confirmDeleteGroupId == id;
    final small = Theme.of(context).textTheme.bodySmall;
    final label = Theme.of(context).textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
    );
    final currentColor = g.color;
    final def = defaultGroupOf(id);
    final palette = <String>{
      ...topicGroupPalette,
      if (def != null) def.color,
      '#91d7e3',
      '#b7bdf8',
      '#f4dbd6',
      '#ed8796',
    }.toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Name
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: ValueKey('group-name-$id'),
                  controller: _name,
                  enabled: !widget.disabled,
                  maxLength: groupNameMax,
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    labelText: i18n.tr('groupName'),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (v) => state.renameGroup(id, v),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: ValueKey('group-rename-$id'),
                onPressed: widget.disabled
                    ? null
                    : () => state.renameGroup(id, _name.text),
                child: Text(i18n.tr('groupRename')),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Colour
          Text(i18n.tr('groupColour'), style: label),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              Tooltip(
                message: i18n.tr('groupColourDefault'),
                child: ChoiceChip(
                  key: ValueKey('group-colour-$id-default'),
                  label: const Icon(Icons.auto_awesome, size: 14),
                  selected: currentColor.isEmpty,
                  onSelected: widget.disabled ? null : (_) => state.setGroupColor(id, ''),
                ),
              ),
              for (final hex in palette)
                InkWell(
                  key: ValueKey('group-colour-$id-$hex'),
                  customBorder: const CircleBorder(),
                  onTap: widget.disabled ? null : () => state.setGroupColor(id, hex),
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: Color(0xff000000 | int.parse(hex.substring(1), radix: 16)),
                      shape: BoxShape.circle,
                      border: Border.all(
                        width: currentColor == hex ? 3 : 1,
                        color: currentColor == hex ? scheme.onSurface : scheme.outlineVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // Symbol
          Text(i18n.tr('groupSymbol'), style: label),
          const SizedBox(height: 4),
          Wrap(
            spacing: 2,
            runSpacing: 2,
            children: [
              for (final icon in topicGroupIcons)
                IconButton(
                  key: ValueKey('group-icon-$id-$icon'),
                  isSelected: state.groupIconName(id) == icon,
                  style: IconButton.styleFrom(
                    backgroundColor: state.groupIconName(id) == icon
                        ? scheme.secondaryContainer
                        : null,
                  ),
                  icon: Icon(groupIconData(icon), size: 18),
                  onPressed: widget.disabled ? null : () => state.setGroupIcon(id, icon),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // Pinned topics
          Text(i18n.tr('groupPinned'), style: label),
          const SizedBox(height: 4),
          if (g.topics.isEmpty)
            Text(i18n.tr('groupNoPinned'), style: small)
          else
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final t in g.topics)
                  InputChip(
                    key: ValueKey('group-topic-$id-$t'),
                    label: Text(t, style: small),
                    deleteButtonTooltipMessage: i18n.tr('groupUnpin'),
                    onDeleted: widget.disabled ? null : () => state.pinTopicToGroup(t, null),
                  ),
              ],
            ),
          const SizedBox(height: 10),
          // Rules
          Text(i18n.tr('groupRules'), style: label),
          const SizedBox(height: 4),
          if (g.rules.isEmpty)
            Text(i18n.tr('groupNoRules'), style: small)
          else
            for (var i = 0; i < g.rules.length; i++)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      i18n.tr('ruleLine', [
                        _fieldLabel(g.rules[i].field),
                        _matchLabel(g.rules[i].match),
                        g.rules[i].text,
                      ]),
                      style: small,
                    ),
                  ),
                  IconButton(
                    key: ValueKey('rule-edit-$id-$i'),
                    tooltip: i18n.tr('ruleEdit'),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    onPressed: widget.disabled ? null : () => _startEdit(g.rules[i], i),
                  ),
                  IconButton(
                    key: ValueKey('rule-remove-$id-$i'),
                    tooltip: i18n.tr('ruleRemove'),
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: widget.disabled ? null : () => state.removeRule(id, i),
                  ),
                ],
              ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<String>(
                key: ValueKey('rule-field-$id'),
                value: _field,
                isDense: true,
                items: [
                  for (final f in ruleFields)
                    DropdownMenuItem(value: f, child: Text(_fieldLabel(f))),
                ],
                onChanged: widget.disabled
                    ? null
                    : (v) => setState(() => _field = v ?? 'topic'),
              ),
              DropdownButton<String>(
                key: ValueKey('rule-match-$id'),
                value: _match,
                isDense: true,
                items: [
                  for (final m in ruleMatches)
                    if (state.isDeveloperMode || m != 'regex' || _match == 'regex')
                      DropdownMenuItem(value: m, child: Text(_matchLabel(m))),
                ],
                onChanged: widget.disabled
                    ? null
                    : (v) => setState(() => _match = v ?? 'contains'),
              ),
              SizedBox(
                width: 180,
                child: TextField(
                  key: ValueKey('rule-text-$id'),
                  controller: _ruleText,
                  enabled: !widget.disabled,
                  maxLength: ruleTextMax,
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    labelText: i18n.tr('ruleText'),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _saveRule(),
                ),
              ),
              FilledButton.tonal(
                key: ValueKey('rule-save-$id'),
                onPressed: widget.disabled ? null : _saveRule,
                child: Text(i18n.tr(_editIndex == null ? 'ruleAdd' : 'ruleSave')),
              ),
              if (_editIndex != null)
                TextButton(
                  key: ValueKey('rule-cancel-$id'),
                  onPressed: state.cancelRuleEdit,
                  child: Text(i18n.tr('cancel')),
                ),
            ],
          ),
          if (_ruleError != null) ...[
            const SizedBox(height: 4),
            Text(
              _ruleError!,
              key: ValueKey('rule-error-$id'),
              style: small?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: 12),
          if (confirmingDelete) ...[
            Text(
              i18n.tr('groupDeleteHint'),
              style: small?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 6),
          ],
          OutlinedButton(
            key: ValueKey('group-delete-$id'),
            style: confirmingDelete
                ? OutlinedButton.styleFrom(
                    foregroundColor: scheme.error,
                    side: BorderSide(color: scheme.error),
                  )
                : null,
            onPressed: widget.disabled ? null : () => state.requestOrConfirmDeleteGroup(id),
            child: Text(i18n.tr(confirmingDelete ? 'groupDeleteReally' : 'groupDelete')),
          ),
        ],
      ),
    );
  }
}
