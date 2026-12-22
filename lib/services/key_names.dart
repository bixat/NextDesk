import 'package:bixat_key_mouse/bixat_key_mouse.dart';

const _aliases = <String, UniversalKey>{
  'cmd': UniversalKey.leftCommand,
  'command': UniversalKey.leftCommand,
  'meta': UniversalKey.leftCommand,
  'super': UniversalKey.leftCommand,
  'win': UniversalKey.leftCommand,
  'ctrl': UniversalKey.leftControl,
  'control': UniversalKey.leftControl,
  'alt': UniversalKey.leftAlt,
  'option': UniversalKey.leftAlt,
  'opt': UniversalKey.leftAlt,
  'shift': UniversalKey.leftShift,
  'fn': UniversalKey.function,
  'enter': UniversalKey.returnKey,
  'return': UniversalKey.returnKey,
  'esc': UniversalKey.escape,
  'backspace': UniversalKey.delete,
  'del': UniversalKey.forwardDelete,
  'up': UniversalKey.arrowUp,
  'down': UniversalKey.arrowDown,
  'left': UniversalKey.arrowLeft,
  'right': UniversalKey.arrowRight,
  'pgup': UniversalKey.pageUp,
  'pgdn': UniversalKey.pageDown,
  '`': UniversalKey.grave,
  '-': UniversalKey.minus,
  '=': UniversalKey.equal,
  '[': UniversalKey.leftBracket,
  ']': UniversalKey.rightBracket,
  ';': UniversalKey.semicolon,
  "'": UniversalKey.quote,
  ',': UniversalKey.comma,
  '.': UniversalKey.period,
  '/': UniversalKey.slash,
  '\\': UniversalKey.backslash,
};

/// Turns key names into keys. Accepts the [UniversalKey] names
/// (`leftCommand`, `arrowUp`), common aliases (`cmd`, `ctrl`, `enter`, `esc`),
/// single characters (`a`, `1`, `/`), and combos in one string
/// (`"cmd+shift+t"`). Throws [ArgumentError] naming any key it does not know.
List<UniversalKey> parseKeys(List<Object?> names) {
  final keys = <UniversalKey>[];
  final unknown = <String>[];
  for (final raw in names) {
    final text = raw.toString().trim();
    final parts = text.length > 1 && text.contains('+')
        ? text.split('+').map((p) => p.trim()).where((p) => p.isNotEmpty)
        : [text];
    for (final part in parts) {
      final key = _lookup(part);
      if (key == null) {
        unknown.add(part);
      } else {
        keys.add(key);
      }
    }
  }
  if (unknown.isNotEmpty) {
    throw ArgumentError('Unknown key name(s): ${unknown.join(', ')}. '
        'Use names like leftCommand, leftShift, returnKey, arrowUp, a, 1, '
        'or aliases like cmd, ctrl, alt, enter, esc.');
  }
  if (keys.isEmpty) throw ArgumentError('No keys given');
  return keys;
}

UniversalKey? _lookup(String name) {
  for (final key in UniversalKey.values) {
    if (key.name == name) return key;
  }
  final lower = name.toLowerCase();
  if (_aliases[lower] case final key?) return key;
  for (final key in UniversalKey.values) {
    if (key.name.toLowerCase() == lower) return key;
  }
  if (RegExp(r'^[0-9]$').hasMatch(name)) {
    return UniversalKey.values.firstWhere((k) => k.name == 'num$name');
  }
  return null;
}
