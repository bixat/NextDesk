import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextdesk/services/app_rules.dart';

void main() {
  test('messaging and terminal apps ask first by default', () {
    final rules = AppRules.defaults;
    expect(rules.policyFor(name: 'Telegram', bundleId: 'ru.keepcoder.Telegram'),
        AppPolicy.ask);
    expect(
        Platform.isWindows
            ? rules.policyFor(name: 'powershell', bundleId: 'powershell.exe')
            : rules.policyFor(name: 'Terminal', bundleId: 'com.apple.Terminal'),
        AppPolicy.ask);
    expect(rules.policyFor(name: 'TextEdit', bundleId: 'com.apple.TextEdit'),
        AppPolicy.allow);
  });

  test('matches by name or bundle id, ignoring case', () {
    final rules = const AppRules(rules: {}).withRule('com.apple.Safari', AppPolicy.block);
    expect(rules.policyFor(name: 'Safari', bundleId: 'COM.APPLE.SAFARI'),
        AppPolicy.block);
    final byName = const AppRules(rules: {}).withRule('safari', AppPolicy.ask);
    expect(byName.policyFor(name: 'Safari', bundleId: 'x'), AppPolicy.ask);
  });

  test('the default applies to apps without a rule', () {
    final rules = AppRules.defaults.withDefault(AppPolicy.ask);
    expect(rules.policyFor(name: 'Finder', bundleId: 'com.apple.finder'),
        AppPolicy.ask);
  });

  test('removing a rule falls back to the default', () {
    final rules = AppRules.defaults.withRule('TELEGRAM', null);
    expect(rules.policyFor(name: 'Telegram', bundleId: ''), AppPolicy.allow);
  });

  test('survives a round trip through JSON', () {
    final rules = AppRules.defaults
        .withRule('Figma', AppPolicy.block)
        .withDefault(AppPolicy.ask);
    final back = AppRules.fromJson(rules.toJson());
    expect(back.defaultPolicy, AppPolicy.ask);
    expect(back.policyFor(name: 'Figma', bundleId: ''), AppPolicy.block);
    expect(back.policyFor(name: 'Telegram', bundleId: ''), AppPolicy.ask);
  });

  test('broken JSON gives the safe defaults', () {
    expect(AppRules.fromJson('{nope').policyFor(name: 'WhatsApp', bundleId: ''),
        AppPolicy.ask);
  });

  test('strictest picks block over ask over allow', () {
    expect(AppRules.strictest([AppPolicy.allow, AppPolicy.ask]), AppPolicy.ask);
    expect(AppRules.strictest([AppPolicy.ask, AppPolicy.block, AppPolicy.allow]),
        AppPolicy.block);
    expect(AppRules.strictest([]), AppPolicy.allow);
  });
}
