import 'package:bixat_key_mouse/bixat_key_mouse.dart';
import 'package:nextdesk/services/desktop_controller.dart';
import 'package:nextdesk/services/element_matcher.dart';
import 'package:nextdesk/services/key_names.dart';
import 'package:nextdesk/services/platform_key_codes.dart';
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

  group('windowsKeyCombination', () {
    test('maps keys to virtual-key codes', () {
      expect(windowsKeyCombination(parseKeys(['a'])).codes, [0x41]);
      expect(windowsKeyCombination(parseKeys(['z'])).codes, [0x5A]);
      expect(windowsKeyCombination(parseKeys(['0'])).codes, [0x30]);
      expect(windowsKeyCombination(parseKeys(['enter'])).codes, [0x0D]);
      expect(windowsKeyCombination(parseKeys(['backspace'])).codes, [0x08]);
      expect(windowsKeyCombination(parseKeys(['f12'])).codes, [0x7B]);
      expect(windowsKeyCombination(parseKeys(['arrowLeft'])).codes, [0x25]);
    });

    test('reports modifiers as flags', () {
      final c = windowsKeyCombination(parseKeys(['ctrl', 'shift', 's']));
      expect(c.codes, [0x53]);
      expect(c.flags, 2 | 1);
    });

    test('covers the same keys as macOS, except fn', () {
      for (final key in macKeyCodes.keys) {
        expect(windowsKeyCodes[key], isNotNull, reason: key.name);
      }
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

  test('installed apps match rules by name or bundle id', () {
    const app = InstalledApp(
        name: 'Telegram', bundleId: 'ru.keepcoder.Telegram', displayName: 'Telegram');
    expect(app.matches('telegram'), isTrue);
    expect(app.matches('RU.KEEPCODER.TELEGRAM'), isTrue);
    expect(app.matches('Tele'), isFalse);
    expect(app.matches(''), isFalse);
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
