import 'dart:io';

import 'package:bixat_key_mouse/bixat_key_mouse.dart';

/// macOS virtual key codes (`kVK_*` in Carbon's Events.h), for sending keys
/// to one app in the background.
const macKeyCodes = <UniversalKey, int>{
  UniversalKey.a: 0,
  UniversalKey.s: 1,
  UniversalKey.d: 2,
  UniversalKey.f: 3,
  UniversalKey.h: 4,
  UniversalKey.g: 5,
  UniversalKey.z: 6,
  UniversalKey.x: 7,
  UniversalKey.c: 8,
  UniversalKey.v: 9,
  UniversalKey.b: 11,
  UniversalKey.q: 12,
  UniversalKey.w: 13,
  UniversalKey.e: 14,
  UniversalKey.r: 15,
  UniversalKey.y: 16,
  UniversalKey.t: 17,
  UniversalKey.num1: 18,
  UniversalKey.num2: 19,
  UniversalKey.num3: 20,
  UniversalKey.num4: 21,
  UniversalKey.num6: 22,
  UniversalKey.num5: 23,
  UniversalKey.equal: 24,
  UniversalKey.num9: 25,
  UniversalKey.num7: 26,
  UniversalKey.minus: 27,
  UniversalKey.num8: 28,
  UniversalKey.num0: 29,
  UniversalKey.rightBracket: 30,
  UniversalKey.o: 31,
  UniversalKey.u: 32,
  UniversalKey.leftBracket: 33,
  UniversalKey.i: 34,
  UniversalKey.p: 35,
  UniversalKey.returnKey: 36,
  UniversalKey.l: 37,
  UniversalKey.j: 38,
  UniversalKey.quote: 39,
  UniversalKey.k: 40,
  UniversalKey.semicolon: 41,
  UniversalKey.backslash: 42,
  UniversalKey.comma: 43,
  UniversalKey.slash: 44,
  UniversalKey.n: 45,
  UniversalKey.m: 46,
  UniversalKey.period: 47,
  UniversalKey.tab: 48,
  UniversalKey.space: 49,
  UniversalKey.grave: 50,
  UniversalKey.delete: 51,
  UniversalKey.escape: 53,
  UniversalKey.numPadDecimal: 65,
  UniversalKey.numPadMultiply: 67,
  UniversalKey.numPadAdd: 69,
  UniversalKey.numPadDivide: 75,
  UniversalKey.numPadEnter: 76,
  UniversalKey.numPadSubtract: 78,
  UniversalKey.numPad0: 82,
  UniversalKey.numPad1: 83,
  UniversalKey.numPad2: 84,
  UniversalKey.numPad3: 85,
  UniversalKey.numPad4: 86,
  UniversalKey.numPad5: 87,
  UniversalKey.numPad6: 88,
  UniversalKey.numPad7: 89,
  UniversalKey.numPad8: 91,
  UniversalKey.numPad9: 92,
  UniversalKey.f1: 122,
  UniversalKey.f2: 120,
  UniversalKey.f3: 99,
  UniversalKey.f4: 118,
  UniversalKey.f5: 96,
  UniversalKey.f6: 97,
  UniversalKey.f7: 98,
  UniversalKey.f8: 100,
  UniversalKey.f9: 101,
  UniversalKey.f10: 109,
  UniversalKey.f11: 103,
  UniversalKey.f12: 111,
  UniversalKey.f13: 105,
  UniversalKey.f14: 107,
  UniversalKey.f15: 113,
  UniversalKey.f16: 106,
  UniversalKey.f17: 64,
  UniversalKey.f18: 79,
  UniversalKey.f19: 80,
  UniversalKey.f20: 90,
  UniversalKey.help: 114,
  UniversalKey.home: 115,
  UniversalKey.pageUp: 116,
  UniversalKey.forwardDelete: 117,
  UniversalKey.end: 119,
  UniversalKey.pageDown: 121,
  UniversalKey.arrowLeft: 123,
  UniversalKey.arrowRight: 124,
  UniversalKey.arrowDown: 125,
  UniversalKey.arrowUp: 126,
};

/// `CGEventFlags` bits for the modifier keys.
const macModifierFlags = <UniversalKey, int>{
  UniversalKey.leftShift: 0x20000,
  UniversalKey.rightShift: 0x20000,
  UniversalKey.leftControl: 0x40000,
  UniversalKey.rightControl: 0x40000,
  UniversalKey.leftAlt: 0x80000,
  UniversalKey.rightAlt: 0x80000,
  UniversalKey.leftCommand: 0x100000,
  UniversalKey.rightCommand: 0x100000,
  UniversalKey.function: 0x800000,
};

/// Windows virtual-key codes (`VK_*`), for posting keys to one app.
final windowsKeyCodes = <UniversalKey, int>{
  for (var i = 0; i < 26; i++)
    UniversalKey.values.byName(String.fromCharCode(0x61 + i)): 0x41 + i,
  for (var i = 0; i < 10; i++) UniversalKey.values.byName('num$i'): 0x30 + i,
  for (var i = 0; i < 10; i++) UniversalKey.values.byName('numPad$i'): 0x60 + i,
  for (var i = 1; i <= 20; i++) UniversalKey.values.byName('f$i'): 0x6F + i,
  UniversalKey.equal: 0xBB,
  UniversalKey.minus: 0xBD,
  UniversalKey.rightBracket: 0xDD,
  UniversalKey.leftBracket: 0xDB,
  UniversalKey.quote: 0xDE,
  UniversalKey.semicolon: 0xBA,
  UniversalKey.backslash: 0xDC,
  UniversalKey.comma: 0xBC,
  UniversalKey.slash: 0xBF,
  UniversalKey.period: 0xBE,
  UniversalKey.grave: 0xC0,
  UniversalKey.numPadDecimal: 0x6E,
  UniversalKey.numPadMultiply: 0x6A,
  UniversalKey.numPadAdd: 0x6B,
  UniversalKey.numPadDivide: 0x6F,
  UniversalKey.numPadEnter: 0x0D,
  UniversalKey.numPadSubtract: 0x6D,
  UniversalKey.returnKey: 0x0D,
  UniversalKey.tab: 0x09,
  UniversalKey.space: 0x20,
  UniversalKey.delete: 0x08,
  UniversalKey.escape: 0x1B,
  UniversalKey.help: 0x2F,
  UniversalKey.home: 0x24,
  UniversalKey.end: 0x23,
  UniversalKey.pageUp: 0x21,
  UniversalKey.pageDown: 0x22,
  UniversalKey.forwardDelete: 0x2E,
  UniversalKey.arrowLeft: 0x25,
  UniversalKey.arrowUp: 0x26,
  UniversalKey.arrowRight: 0x27,
  UniversalKey.arrowDown: 0x28,
};

/// Modifier bits NextDesk's Windows code understands (it refuses them: see
/// `PostKeys` in windows/runner/native_bridge.cpp).
const windowsModifierFlags = <UniversalKey, int>{
  UniversalKey.leftShift: 1,
  UniversalKey.rightShift: 1,
  UniversalKey.leftControl: 2,
  UniversalKey.rightControl: 2,
  UniversalKey.leftAlt: 4,
  UniversalKey.rightAlt: 4,
  UniversalKey.leftCommand: 8,
  UniversalKey.rightCommand: 8,
};

/// [macKeyCombination] or [windowsKeyCombination] for this computer.
({List<int> codes, int flags}) backgroundKeyCombination(
        List<UniversalKey> keys) =>
    Platform.isWindows ? windowsKeyCombination(keys) : macKeyCombination(keys);

/// Splits [keys] into macOS key codes to press and modifier flags to hold.
/// Throws [ArgumentError] for keys that cannot be sent in the background
/// (media keys, Caps Lock) or a combination with only modifiers.
({List<int> codes, int flags}) macKeyCombination(List<UniversalKey> keys) =>
    _combination(keys, macKeyCodes, macModifierFlags);

/// Like [macKeyCombination], with Windows virtual-key codes.
({List<int> codes, int flags}) windowsKeyCombination(List<UniversalKey> keys) =>
    _combination(keys, windowsKeyCodes, windowsModifierFlags);

({List<int> codes, int flags}) _combination(List<UniversalKey> keys,
    Map<UniversalKey, int> keyCodes, Map<UniversalKey, int> modifierFlags) {
  var flags = 0;
  final codes = <int>[];
  final unsupported = <String>[];
  for (final key in keys) {
    final flag = modifierFlags[key];
    final code = keyCodes[key];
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
