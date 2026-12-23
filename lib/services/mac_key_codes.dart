import 'package:bixat_key_mouse/bixat_key_mouse.dart';

/// macOS virtual key codes (`kVK_*` in Carbon's Events.h), for sending keys
/// to one app in the background.
const macKeyCodes = <UniversalKey, int>{
  UniversalKey.a: 0, UniversalKey.s: 1, UniversalKey.d: 2, UniversalKey.f: 3,
  UniversalKey.h: 4, UniversalKey.g: 5, UniversalKey.z: 6, UniversalKey.x: 7,
  UniversalKey.c: 8, UniversalKey.v: 9, UniversalKey.b: 11, UniversalKey.q: 12,
  UniversalKey.w: 13, UniversalKey.e: 14, UniversalKey.r: 15,
  UniversalKey.y: 16, UniversalKey.t: 17, UniversalKey.num1: 18,
  UniversalKey.num2: 19, UniversalKey.num3: 20, UniversalKey.num4: 21,
  UniversalKey.num6: 22, UniversalKey.num5: 23, UniversalKey.equal: 24,
  UniversalKey.num9: 25, UniversalKey.num7: 26, UniversalKey.minus: 27,
  UniversalKey.num8: 28, UniversalKey.num0: 29, UniversalKey.rightBracket: 30,
  UniversalKey.o: 31, UniversalKey.u: 32, UniversalKey.leftBracket: 33,
  UniversalKey.i: 34, UniversalKey.p: 35, UniversalKey.returnKey: 36,
  UniversalKey.l: 37, UniversalKey.j: 38, UniversalKey.quote: 39,
  UniversalKey.k: 40, UniversalKey.semicolon: 41, UniversalKey.backslash: 42,
  UniversalKey.comma: 43, UniversalKey.slash: 44, UniversalKey.n: 45,
  UniversalKey.m: 46, UniversalKey.period: 47, UniversalKey.tab: 48,
  UniversalKey.space: 49, UniversalKey.grave: 50, UniversalKey.delete: 51,
  UniversalKey.escape: 53, UniversalKey.numPadDecimal: 65,
  UniversalKey.numPadMultiply: 67, UniversalKey.numPadAdd: 69,
  UniversalKey.numPadDivide: 75, UniversalKey.numPadEnter: 76,
  UniversalKey.numPadSubtract: 78, UniversalKey.numPad0: 82,
  UniversalKey.numPad1: 83, UniversalKey.numPad2: 84, UniversalKey.numPad3: 85,
  UniversalKey.numPad4: 86, UniversalKey.numPad5: 87, UniversalKey.numPad6: 88,
  UniversalKey.numPad7: 89, UniversalKey.numPad8: 91, UniversalKey.numPad9: 92,
  UniversalKey.f1: 122, UniversalKey.f2: 120, UniversalKey.f3: 99,
  UniversalKey.f4: 118, UniversalKey.f5: 96, UniversalKey.f6: 97,
  UniversalKey.f7: 98, UniversalKey.f8: 100, UniversalKey.f9: 101,
  UniversalKey.f10: 109, UniversalKey.f11: 103, UniversalKey.f12: 111,
  UniversalKey.f13: 105, UniversalKey.f14: 107, UniversalKey.f15: 113,
  UniversalKey.f16: 106, UniversalKey.f17: 64, UniversalKey.f18: 79,
  UniversalKey.f19: 80, UniversalKey.f20: 90, UniversalKey.help: 114,
  UniversalKey.home: 115, UniversalKey.pageUp: 116,
  UniversalKey.forwardDelete: 117, UniversalKey.end: 119,
  UniversalKey.pageDown: 121, UniversalKey.arrowLeft: 123,
  UniversalKey.arrowRight: 124, UniversalKey.arrowDown: 125,
  UniversalKey.arrowUp: 126,
};

/// `CGEventFlags` bits for the modifier keys.
const macModifierFlags = <UniversalKey, int>{
  UniversalKey.leftShift: 0x20000, UniversalKey.rightShift: 0x20000,
  UniversalKey.leftControl: 0x40000, UniversalKey.rightControl: 0x40000,
  UniversalKey.leftAlt: 0x80000, UniversalKey.rightAlt: 0x80000,
  UniversalKey.leftCommand: 0x100000, UniversalKey.rightCommand: 0x100000,
  UniversalKey.function: 0x800000,
};

/// Splits [keys] into key codes to press and modifier flags to hold.
/// Throws [ArgumentError] for keys that cannot be sent in the background
/// (media keys, Caps Lock) or a combination with only modifiers.
({List<int> codes, int flags}) macKeyCombination(List<UniversalKey> keys) {
  var flags = 0;
  final codes = <int>[];
  final unsupported = <String>[];
  for (final key in keys) {
    final flag = macModifierFlags[key];
    final code = macKeyCodes[key];
    if (flag != null) {
      flags |= flag;
    } else if (code != null) {
      codes.add(code);
    } else {
      unsupported.add(key.name);
    }
  }
  if (unsupported.isNotEmpty) {
    throw ArgumentError('These keys cannot be sent to an app in the '
        'background: ${unsupported.join(', ')}. Leave out "app" to press '
        'them for real.');
  }
  if (codes.isEmpty) {
    throw ArgumentError('Pressing only modifier keys does nothing in the '
        'background; add the key they go with, e.g. ["cmd", "s"].');
  }
  return (codes: codes, flags: flags);
}
