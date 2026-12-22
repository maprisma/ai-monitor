part of 'connect.dart';

bool _structured(_AgentSpec spec) =>
    spec.style == 'toml' || spec.style == 'yaml';

typedef _StructuredDoc = ({Map root, Map? entry});

_StructuredDoc _readStructured(String text, _AgentSpec spec, String show) {
  try {
    final Object? parsed = spec.style == 'toml'
        ? TomlDocument.parse(text).toMap()
        : loadYaml(text);
    final root = parsed ?? <String, Object?>{};
    if (root is! Map ||
        (parsed == null &&
            text.trim().isNotEmpty &&
            !const LineSplitter()
                .convert(text)
                .every(
                  (s) => s.trim().isEmpty || s.trimLeft().startsWith('#'),
                ))) {
      throw const FormatException();
    }
    final group = root[spec.key];
    if (root.containsKey(spec.key) && group is! Map) {
      throw const FormatException();
    }
    final entry = group?[connectServerName];
    if (group?.containsKey(connectServerName) == true && entry is! Map) {
      throw const FormatException();
    }
    return (root: root, entry: entry as Map?);
  } on Object {
    throw ConnectError(
      'Cannot safely read $show. Check its ${spec.style.toUpperCase()} syntax and ${spec.key} section.',
    );
  }
}

String _structuredKind(Map entry, _AgentSpec spec, _Ctx ctx) => _entryKind(
  spec.style == 'yaml' ? {...entry, 'command': entry['cmd']} : entry,
  spec.style,
  ctx.serverCmd,
);

// Only remove our simple table. Never reserialize unrelated TOML settings.
String _editToml(String text, Map? old, Map<String, Object?>? next, Map state) {
  final newline = text.contains('\r\n') ? '\r\n' : '\n';
  if (old != null) {
    final block = RegExp(
      r'^\[mcp_servers\.ai-monitor\][ \t]*\r?\n(?:[ \t]*(?:command|args|enabled)[ \t]*=[^\r\n]*(?:\r?\n|$))+',
      multiLine: true,
    );
    final matches = block.allMatches(text);
    if (matches.length != 1) throw const FormatException();
    final match = matches.single;
    text = text.replaceRange(match.start, match.end, '');
    if (state['added_newline'] == true &&
        match.start == text.length &&
        text.endsWith(newline)) {
      text = text.substring(0, text.length - newline.length);
    }
  }
  if (next == null) return text;
  final separator = text.isNotEmpty && !text.endsWith('\n');
  state['added_newline'] = separator;
  final body = TomlDocument.fromMap(
    next,
  ).toString().trimRight().replaceAll('\n', newline);
  return '$text${separator ? newline : ''}[mcp_servers.ai-monitor]$newline$body$newline';
}

({bool changed, String? prevEntryJson}) _editStructured(
  _AgentSpec spec,
  _Ctx ctx,
  _ConnectData data, {
  required bool add,
  Map<String, Object?>? override,
  bool switchToApp = false,
}) {
  final path = ctx.resolve(spec.config)!;
  final show = ctx.show(path);
  final cmd = ctx.serverCmd;
  final goose = spec.style == 'yaml';
  final defaults = <String, Object?>{
    if (goose) ...{
      'enabled': true,
      'type': 'stdio',
      'name': connectServerName,
      'cmd': cmd.first,
      'envs': <String, String>{},
      'timeout': 300,
    } else
      'command': cmd.first,
    'args': cmd.sublist(1),
  };
  String? previous;
  late Map<String, Object?> state;
  final changed = _editFile(path, spec.maxBytes, ctx, (original) {
    state = data.fileState(path);
    final text = original ?? '';
    final doc = _readStructured(text, spec, show);
    final old = doc.entry;
    final key = spec.key;
    if (old == null && !add) return null;
    if (old != null) {
      final kind = _structuredKind(old, spec, ctx);
      if (kind == 'foreign') throw ConnectError(_foreignProblem(ctx, path));
      if (add &&
          override == null &&
          old['enabled'] != false &&
          (kind == 'current' || (kind == 'plugin' && !switchToApp))) {
        return null;
      }
      // Never copy private environment settings into the undo journal.
      if (old.keys.any((k) => !defaults.containsKey(k) && k != 'enabled') ||
          (goose &&
              (old['type'] != 'stdio' ||
                  old['name'] != connectServerName ||
                  (old['envs'] != null &&
                      (old['envs'] is! Map || old['envs'].isNotEmpty))))) {
        throw ConnectError(
          'The AI Monitor entry in $show has custom settings. Edit it by hand.',
        );
      }
    }
    try {
      previous = old == null ? null : jsonEncode(old);
      final next = add ? (override ?? defaults) : null;
      final expected = Map.of(doc.root);
      final group = Map.of((expected[key] as Map?) ?? {});
      final createGroup = !expected.containsKey(key);
      if (old == null) {
        state['created_file'] = original == null;
        state['created_container'] = createGroup;
      }
      if (add) {
        group[connectServerName] = next;
      } else {
        group.remove(connectServerName);
      }
      final removeGroup = group.isEmpty && state['created_container'] == true;
      if (removeGroup) {
        expected.remove(key);
      } else {
        expected[key] = group;
      }
      String result;
      if (goose) {
        final editor = YamlEditor(text);
        if (add) {
          if (doc.root.isEmpty && text.trim().isEmpty) {
            editor.update([], expected);
          } else if (createGroup) {
            editor.update([key], group);
          } else {
            editor.update([key, connectServerName], next);
          }
        } else {
          editor.remove([key, if (!removeGroup) connectServerName]);
        }
        result = editor.toString();
      } else {
        result = _editToml(text, old, next, state);
      }
      final actual = _readStructured(result, spec, show).root;
      if (!const DeepCollectionEquality().equals(expected, actual) ||
          utf8.encode(result).length > spec.maxBytes) {
        throw const FormatException();
      }
      if (!add &&
          state['created_file'] == true &&
          (result.trim().isEmpty || result.trim() == '{}')) {
        return _deleteSentinel;
      }
      return result;
    } on Object {
      throw ConnectError(
        'Cannot safely update $show. Use the manual setup guide.',
      );
    }
  });
  if (changed) data.setFileState(path, add ? state : {});
  return (changed: changed, prevEntryJson: changed ? previous : null);
}
