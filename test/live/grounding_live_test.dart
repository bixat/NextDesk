// Measures how often each grounding model clicks inside the right element of
// a synthetic app window. Calls OpenRouter, so it only runs with a key:
//
//   OPENROUTER_API_KEY=sk-or-... flutter test test/live --run-skipped
@Tags(['live'])
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nextdesk/services/config_service.dart';
import 'package:nextdesk/services/grounding.dart';
import 'package:nextdesk/services/screen_capture_service.dart';
import 'package:nextdesk/services/vision_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Target {
  final String description;
  final String label;
  final int x, y, w, h;
  const Target(this.description, this.label, this.x, this.y, this.w, this.h);
}

const targets = [
  Target('Back button in the toolbar', 'Back', 20, 14, 80, 34),
  Target('Share button', 'Share', 1120, 14, 90, 34),
  Target('the search field', 'Search', 820, 14, 260, 34),
  Target('Drafts in the sidebar', 'Drafts', 10, 140, 200, 32),
  Target('Archive in the sidebar', 'Archive', 10, 220, 200, 32),
  Target('the Save Changes button', 'Save Changes', 1060, 790, 170, 40),
  Target('the Cancel button', 'Cancel', 930, 790, 110, 40),
  Target('Remember me checkbox', 'Remember me', 300, 600, 180, 28),
  Target('Delete Account link', 'Delete Account', 300, 700, 170, 28),
  Target('the Settings tab', 'Settings', 520, 80, 120, 34),
];

ScreenFrame buildFrame() {
  const w = 1344, h = 868;
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(236, 236, 240));
  img.fillRect(image, x1: 0, y1: 0, x2: w, y2: 62, color: img.ColorRgb8(214, 214, 220));
  img.fillRect(image, x1: 0, y1: 62, x2: 220, y2: h, color: img.ColorRgb8(226, 226, 232));
  for (final (label, x) in [('General', 300), ('Accounts', 410), ('Settings', 520), ('Help', 650)]) {
    img.drawString(image, label, font: img.arial24, x: x + 10, y: 84, color: img.ColorRgb8(40, 40, 40));
  }
  img.drawString(image, 'Account preferences', font: img.arial48, x: 300, y: 160, color: img.ColorRgb8(20, 20, 20));
  img.drawString(image, 'Inbox', font: img.arial24, x: 24, y: 106, color: img.ColorRgb8(30, 30, 30));
  img.drawString(image, 'Sent', font: img.arial24, x: 24, y: 186, color: img.ColorRgb8(30, 30, 30));
  for (final t in targets) {
    final isButton = !t.label.contains('Drafts') && !t.label.contains('Archive') &&
        !t.label.contains('Settings') && !t.label.contains('Delete');
    if (isButton) {
      img.fillRect(image, x1: t.x, y1: t.y, x2: t.x + t.w, y2: t.y + t.h,
          color: t.label == 'Save Changes' ? img.ColorRgb8(40, 110, 230) : img.ColorRgb8(250, 250, 252),
          radius: 6);
      img.drawRect(image, x1: t.x, y1: t.y, x2: t.x + t.w, y2: t.y + t.h,
          color: img.ColorRgb8(170, 170, 178), radius: 6);
    }
    if (t.label == 'Remember me') {
      img.drawRect(image, x1: t.x + 2, y1: t.y + 4, x2: t.x + 22, y2: t.y + 24, color: img.ColorRgb8(90, 90, 90));
    }
    final textX = t.label == 'Remember me' ? t.x + 32 : t.x + 10;
    final color = t.label == 'Save Changes'
        ? img.ColorRgb8(255, 255, 255)
        : t.label == 'Delete Account' ? img.ColorRgb8(200, 30, 40) : img.ColorRgb8(30, 30, 30);
    img.drawString(image, t.label == 'Search' ? 'Search' : t.label,
        font: img.arial24, x: textX, y: t.y + (t.h - 24) ~/ 2, color: color);
  }
  final png = img.encodePng(image);
  if (Platform.environment['SAVE_FRAME'] != null) {
    File(Platform.environment['SAVE_FRAME']!).writeAsBytesSync(png);
  }
  // The screen is slightly larger than the image, as on a real Mac, so the
  // test also covers the conversion to screen points.
  return ScreenFrame(png: png, jpeg: png, imageWidth: w, imageHeight: h,
      screenWidth: 1352, screenHeight: 878, capturedAt: DateTime.now());
}

void main() {
  final key = Platform.environment['OPENROUTER_API_KEY'] ?? '';

  test('grounding models hit synthetic targets', () async {
    SharedPreferences.setMockInitialValues({
      'flutter.use_env_openrouter': false,
      'flutter.custom_openrouter_key': key,
    });
    final config = ConfigService();
    await config.initialize();
    await config.setCustomOpenRouterKey(key);
    await config.setUseEnvOpenRouter(false);
    final frame = buildFrame();
    const sx = 1352 / 1344, sy = 878 / 868;

    final only = Platform.environment['MODELS']?.split(',');
    for (final model in GroundingModel.presets) {
      if (only != null && !only.contains(model.id)) continue;
      await config.setGroundingModel(model.id, model.format);
      var hits = 0;
      final misses = <String>[];
      final watch = Stopwatch()..start();
      for (final t in targets) {
        final r = await VisionService.detectElementPosition(frame, t.description, config);
        final inside = r.isSuccess &&
            r.x! >= t.x * sx - 4 && r.x! <= (t.x + t.w) * sx + 4 &&
            r.y! >= t.y * sy - 4 && r.y! <= (t.y + t.h) * sy + 4;
        if (inside) {
          hits++;
        } else {
          misses.add('${t.label}: ${r.isSuccess ? '(${r.x},${r.y})' : r.errorMessage?.split('\n').first}');
        }
      }
      // ignore: avoid_print
      print('${model.id}: $hits/${targets.length} hits, '
          '${(watch.elapsedMilliseconds / targets.length).round()} ms each'
          '${misses.isEmpty ? '' : '\n   misses: ${misses.join(' | ')}'}');
    }
  }, skip: key.isEmpty ? 'Set OPENROUTER_API_KEY to run' : null,
      timeout: const Timeout(Duration(minutes: 15)));
}
