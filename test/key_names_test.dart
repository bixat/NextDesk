import 'package:bixat_key_mouse/bixat_key_mouse.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextdesk/services/key_names.dart';

void main() {
  test('accepts UniversalKey names', () {
    expect(parseKeys(['leftCommand', 'space']),
        [UniversalKey.leftCommand, UniversalKey.space]);
  });

  test('accepts aliases and digits', () {
    expect(parseKeys(['Cmd', 'shift', 'enter', '1']), [
      UniversalKey.leftCommand,
      UniversalKey.leftShift,
      UniversalKey.returnKey,
      UniversalKey.num1,
    ]);
  });

  test('splits combos written as one string', () {
    expect(parseKeys(['cmd+shift+t']),
        [UniversalKey.leftCommand, UniversalKey.leftShift, UniversalKey.t]);
  });

  test('a lone plus or symbol is a key, not a separator', () {
    expect(parseKeys(['cmd', '=']), [UniversalKey.leftCommand, UniversalKey.equal]);
  });

  test('names unknown keys in the error', () {
    expect(
        () => parseKeys(['cmd', 'hyper']),
        throwsA(isA<ArgumentError>()
            .having((e) => e.message, 'message', contains('hyper'))));
  });
}
