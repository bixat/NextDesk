import 'package:bixat_key_mouse/bixat_key_mouse.dart';
import 'package:nextdesk/services/desktop_controller.dart';
import 'package:nextdesk/services/element_matcher.dart';
import 'package:nextdesk/services/key_names.dart';
import 'package:nextdesk/services/mac_key_codes.dart';
import 'package:nextdesk/services/native_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

UiElement el(int id, String role, int x, int y, int w, int h) => UiElement(
    id: id, role: role, label: 'e$id', x: x, y: y, width: w, height: h);

void main() {
  group('macKeyCombination', () {
    test('splits keys into codes and modifier flags', () {
      final c = macKeyCombination(parseKeys(['cmd', 'shift', 't']));
      expect(c.codes, [17]);
      expect(c.flags, 0x100000 | 0x20000);
    });

    test('maps common keys to macOS key codes', () {
      expect(macKeyCombination(parseKeys(['enter'])).codes, [36]);
      expect(macKeyCombination(parseKeys(['esc'])).codes, [53]);
      expect(macKeyCombination(parseKeys(['a'])).codes, [0]);
      expect(macKeyCombination(parseKeys(['8'])).codes, [28]);
      expect(macKeyCombination(parseKeys(['arrowDown'])).codes, [125]);
      expect(macKeyCombination(parseKeys(['delete'])).codes, [51]);
    });

    test('every non-modifier key except media keys has a code', () {
      const media = {
        UniversalKey.volumeUp, UniversalKey.volumeDown, UniversalKey.mute,
        UniversalKey.capsLock,
      };
      for (final key in UniversalKey.values) {
        if (macModifierFlags.containsKey(key) || media.contains(key)) continue;
        expect(macKeyCodes[key], isNotNull, reason: key.name);
      }
    });

    test('codes are unique', () {
      final codes = macKeyCodes.values.toList();
      expect(codes.toSet().length, codes.length);
    });

    test('refuses media keys and modifier-only combinations', () {
      expect(() => macKeyCombination([UniversalKey.mute]),
          throwsArgumentError);
      expect(() => macKeyCombination(parseKeys(['cmd'])), throwsArgumentError);
    });
  });

  group('elementAt', () {
    final elements = [
      el(0, 'Window', 500, 400, 600, 500),
      el(1, 'Group', 500, 300, 300, 200),
      el(2, 'Button', 480, 310, 60, 30),
      el(3, 'TextField', 700, 600, 200, 24),
    ];

    test('picks the smallest control under the point', () {
      expect(elementAt(480, 310, elements)?.id, 2);
      expect(elementAt(650, 600, elements)?.id, 3);
    });

    test('falls back to the smallest container', () {
      expect(elementAt(400, 250, elements)?.id, 1);
      expect(elementAt(250, 600, elements)?.id, 0);
    });

    test('returns null outside every element', () {
      expect(elementAt(10, 10, elements), isNull);
    });
  });

  test('tools that act in an app offer the "app" argument', () {
    final controller = DesktopController();
    for (final name in [
      'get_ui_tree', 'find_element', 'click', 'type_text', 'press_keys'
    ]) {
      final props =
          controller.tool(name)!.inputSchema['properties'] as Map;
      expect(props.containsKey('app'), isTrue, reason: name);
    }
  });
}
