import 'package:flutter_test/flutter_test.dart';
import 'package:nextdesk/services/grounding.dart';

void main() {
  group('parseGroundingAnswer', () {
    test('reads the JSON the prompt asks for', () {
      final a = parseGroundingAnswer(
          '{"found": true, "x": 512, "y": 300, "description": "Save button"}');
      expect(a.point!.x, 512);
      expect(a.point!.y, 300);
      expect(a.description, 'Save button');
    });

    test('reads JSON inside a code fence with surrounding text', () {
      final a = parseGroundingAnswer(
          'Here it is:\n```json\n{"x": "10", "y": 20.5}\n```');
      expect(a.point!.x, 10);
      expect(a.point!.y, 20.5);
    });

    test('reports not found', () {
      final a = parseGroundingAnswer(
          '{"found": false, "description": "a login form"}');
      expect(a.point, isNull);
      expect(a.description, 'a login form');
    });

    test('uses the centre of a Qwen bbox_2d', () {
      final a = parseGroundingAnswer(
          '[{"bbox_2d": [100, 200, 300, 400], "label": "OK"}]');
      expect(a.point!.x, 200);
      expect(a.point!.y, 300);
    });

    test('reads UI-TARS click(start_box=...)', () {
      final a = parseGroundingAnswer("click(start_box='(812,44)')");
      expect(a.point!.x, 812);
      expect(a.point!.y, 44);
    });

    test('reads a four-number box in parentheses', () {
      final a = parseGroundingAnswer('(10,20,30,40)');
      expect(a.point!.x, 20);
      expect(a.point!.y, 30);
    });

    test('reads <point> tags', () {
      final a = parseGroundingAnswer('<point>415 87</point>');
      expect(a.point!.x, 415);
      expect(a.point!.y, 87);
    });

    // Real answers from the live test (test/live) that used to be rejected.
    test('reads both numbers given in "x"', () {
      final a = parseGroundingAnswer(
          '{"found": true, "x": [43, 33], "description": "Back button"}');
      expect(a.point!.x, 43);
      expect(a.point!.y, 33);
      final b = parseGroundingAnswer('{"found": true, "x": [731, 930], "y": 930}');
      expect(b.point!.x, 731);
      expect(b.point!.y, 930);
    });

    test('reads broken JSON from UI-TARS', () {
      expect(parseGroundingAnswer('{"found": true, "x": 59, 30}, "description": "Back"}')
          .point!.y, 30);
      final a = parseGroundingAnswer('{"found": true, "x": 1146, y": 809}');
      expect(a.point!.x, 1146);
      expect(a.point!.y, 809);
      expect(parseGroundingAnswer('{"found": true, "x": 387, 613, "description": "x"}')
          .point!.x, 387);
    });

    test('reads Qwen point_2d with a label', () {
      final a = parseGroundingAnswer(
          '```json\n{"point_2d": [864, 32], "label": "Share button"}\n```');
      expect(a.point!.x, 864);
      expect(a.description, 'Share button');
    });

    test('a copied template is not a point', () {
      expect(
          parseGroundingAnswer(
                  '{"found": true, "x": <int>, "y": <int>, "description": "<what>"}')
              .point,
          isNull);
    });

    test('returns no point for unrelated text', () {
      expect(parseGroundingAnswer('I cannot see it').point, isNull);
    });
  });

  group('toScreenPoint', () {
    test('maps 0-1000 coordinates onto the screen in points', () {
      final p = toScreenPoint(const ModelPoint(500, 250),
          CoordinateFormat.normalized1000,
          imageWidth: 1512,
          imageHeight: 980,
          screenWidth: 1512,
          screenHeight: 982);
      expect(p.x, 756);
      expect(p.y, 246);
    });

    test('scales image pixels to screen points', () {
      // A 2x Retina screen of 1512x982 points, image sent at 1008x644.
      final p = toScreenPoint(const ModelPoint(504, 322), CoordinateFormat.pixels,
          imageWidth: 1008,
          imageHeight: 644,
          screenWidth: 1512,
          screenHeight: 982);
      expect(p.x, 756);
      expect(p.y, 491);
    });

    test('clamps points outside the screen', () {
      final p = toScreenPoint(const ModelPoint(1200, -5),
          CoordinateFormat.normalized1000,
          imageWidth: 100,
          imageHeight: 100,
          screenWidth: 1440,
          screenHeight: 900);
      expect(p.x, 1439);
      expect(p.y, 0);
    });
  });

  group('groundingImageSize', () {
    test('keeps about one pixel per point, in multiples of 28', () {
      final s = groundingImageSize(1512, 982);
      expect(s.width % 28, 0);
      expect(s.height % 28, 0);
      expect((s.width - 1512).abs(), lessThanOrEqualTo(14));
      expect((s.height - 982).abs(), lessThanOrEqualTo(14));
    });

    test('caps very wide screens', () {
      final s = groundingImageSize(3840, 2160);
      expect(s.width, lessThanOrEqualTo(1932));
      expect(s.height / s.width, closeTo(2160 / 3840, 0.02));
    });
  });

  test('each model family gets its own prompt', () {
    String prompt(String id) => buildGroundingPrompt(
        'the Save button', GroundingModel.resolve(id, CoordinateFormat.normalized1000),
        imageWidth: 1344, imageHeight: 868);
    expect(prompt('qwen/qwen3-vl-30b-a3b-instruct'), contains('point_2d'));
    expect(prompt('bytedance/ui-tars-1.5-7b'), startsWith('Output only the coordinate'));
    final generic = prompt('google/gemini-3-flash-preview');
    expect(generic, contains('0 to 1000'));
    expect(generic, isNot(contains('<int>')));
  });

  test('custom model ids keep the chosen coordinate format', () {
    final m = GroundingModel.resolve('acme/vision', CoordinateFormat.pixels);
    expect(m.format, CoordinateFormat.pixels);
    final preset = GroundingModel.resolve(
        'bytedance/ui-tars-1.5-7b', CoordinateFormat.normalized1000);
    expect(preset.format, CoordinateFormat.pixels);
  });
}
