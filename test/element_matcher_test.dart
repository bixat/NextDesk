import 'package:flutter_test/flutter_test.dart';
import 'package:nextdesk/services/element_matcher.dart';
import 'package:nextdesk/services/native_bridge.dart';

UiElement el(int id, String role, String label) => UiElement(
    id: id, role: role, label: label, x: id * 10, y: id * 10, width: 40, height: 20);

void main() {
  final elements = [
    el(1, 'Button', 'Save'),
    el(2, 'Button', 'Save As…'),
    el(3, 'Button', 'Cancel'),
    el(4, 'TextField', 'Search'),
    el(5, 'StaticText', 'Save your changes before closing?'),
  ];

  test('matches a button by its label', () {
    expect(matchUiElement('the Save button', elements)?.id, 1);
  });

  test('matches quoted labels exactly', () {
    expect(matchUiElement('button labelled "Save As…"', elements)?.id, 2);
  });

  test('uses the role word to pick a field', () {
    expect(matchUiElement('search field', elements)?.id, 4);
  });

  test('returns null when nothing matches', () {
    expect(matchUiElement('the Delete button', elements), isNull);
  });

  test('returns null when two elements match equally', () {
    final dupes = [el(1, 'Button', 'OK'), el(2, 'Button', 'OK')];
    expect(matchUiElement('OK button', dupes), isNull);
  });

  test('returns null for descriptions with only role words', () {
    expect(matchUiElement('the button', elements), isNull);
  });
}
