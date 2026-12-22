import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextdesk/config/app_config.dart';

void main() {
  test('AppConfig.version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(r'^version:\s*([^\s+]+)', multiLine: true)
        .firstMatch(pubspec)!
        .group(1);
    expect(AppConfig.version, version);
  });
}
