import 'dart:convert';
import 'dart:math' as math;

/// How a grounding model reports the position of an element.
enum CoordinateFormat {
  /// x and y from 0 to 1000 across the image (Qwen3-VL, Gemini).
  normalized1000,

  /// Pixels of the image that was sent (UI-TARS).
  pixels,
}

/// The prompt a model family was trained to answer. Grounding models answer
/// far more reliably in their own format than in a generic JSON template.
enum PromptStyle {
  /// Generic JSON with x and y; for general models such as Gemini.
  json,

  /// Qwen-VL's `{"point_2d": [x, y]}`.
  qwen,

  /// UI-TARS's grounding prompt, answered with `(x,y)`.
  uiTars,
}

/// A model that can locate UI elements in a screenshot.
class GroundingModel {
  final String id;
  final String label;
  final CoordinateFormat format;
  final PromptStyle style;

  const GroundingModel(this.id, this.label, this.format,
      [this.style = PromptStyle.json]);

  static const presets = <GroundingModel>[
    GroundingModel('qwen/qwen3-vl-235b-a22b-instruct',
        'Qwen3-VL 235B (recommended)', CoordinateFormat.normalized1000,
        PromptStyle.qwen),
    GroundingModel('qwen/qwen3-vl-30b-a3b-instruct', 'Qwen3-VL 30B (faster)',
        CoordinateFormat.normalized1000, PromptStyle.qwen),
    GroundingModel('bytedance/ui-tars-1.5-7b', 'UI-TARS 1.5 7B (cheapest)',
        CoordinateFormat.pixels, PromptStyle.uiTars),
    GroundingModel('google/gemini-3-flash-preview', 'Gemini 3 Flash',
        CoordinateFormat.normalized1000),
  ];

  static GroundingModel get defaultModel => presets.first;

  /// The preset with [id], or a custom model with [fallbackFormat].
  static GroundingModel resolve(String id, CoordinateFormat fallbackFormat) {
    for (final preset in presets) {
      if (preset.id == id) return preset;
    }
    return GroundingModel(id, id, fallbackFormat);
  }
}

/// A point as the model reported it, before conversion to screen points.
class ModelPoint {
  final double x;
  final double y;
  const ModelPoint(this.x, this.y);

  @override
  String toString() => 'ModelPoint($x, $y)';
}

/// What a grounding model said about an element.
class GroundingAnswer {
  /// Null when the model said the element is not on screen.
  final ModelPoint? point;
  final String? description;

  const GroundingAnswer({this.point, this.description});
}

/// Prompt asking [model] for one point on [elementDescription].
String buildGroundingPrompt(String elementDescription, GroundingModel model,
    {required int imageWidth, required int imageHeight}) {
  switch (model.style) {
    case PromptStyle.qwen:
      return 'Locate "$elementDescription" in the screenshot and output the '
          'point at its centre in JSON format: '
          '{"point_2d": [x, y], "label": "short description"}. '
          'If it is not in the screenshot, output '
          '{"found": false, "label": "what is on screen instead"}.';
    case PromptStyle.uiTars:
      return 'Output only the coordinate of one point in your response. '
          'What element matches the following task: $elementDescription';
    case PromptStyle.json:
      break;
  }
  final units = switch (model.format) {
    CoordinateFormat.normalized1000 =>
      'x and y are relative coordinates from 0 to 1000 '
          '(0,0 is the top-left corner, 1000,1000 the bottom-right).',
    CoordinateFormat.pixels =>
      'x and y are pixel coordinates in this ${imageWidth}x$imageHeight image '
          '(0,0 is the top-left corner).',
  };
  return '''Locate this UI element in the screenshot: "$elementDescription"

Answer with one JSON object and no other text, with these keys:
"found" (true or false), "x" and "y" (integers), "description" (what is at that point).
$units
Point at the centre of the element. If it is not visible, set "found" to false and say in "description" what is on screen instead.''';
}

/// Reads a point from a model's answer. Accepts the JSON the prompt asks for,
/// and the formats grounding models tend to fall back to: bounding boxes
/// (`bbox_2d`, `box`), `(x,y)`, `click(start_box='(x,y)')` and `<point>x y</point>`.
GroundingAnswer parseGroundingAnswer(String text) {
  final cleaned = text
      .replaceAll(RegExp(r'```(?:json)?'), '')
      .replaceAll(RegExp(r'<\|box_(?:start|end)\|>'), '')
      .trim();

  final json = _firstJsonObject(cleaned);
  if (json != null) {
    final description = json['description']?.toString() ??
        json['label']?.toString() ??
        json['screenshot_description']?.toString();
    if (json['found'] == false) {
      return GroundingAnswer(description: description);
    }
    final x = _toDouble(json['x']);
    final y = _toDouble(json['y']);
    if (x != null && y != null) {
      return GroundingAnswer(point: ModelPoint(x, y), description: description);
    }
    // Some models put both numbers in "x": {"x": [43, 33]}.
    for (final key in ['point_2d', 'bbox_2d', 'x', 'point', 'bbox', 'box']) {
      final point = _pointFromList(json[key]);
      if (point != null) {
        return GroundingAnswer(point: point, description: description);
      }
    }
  }

  // A JSON array such as [{"bbox_2d": [...]}] or a bare [x1, y1, x2, y2].
  final arrayStart = cleaned.indexOf('[');
  if (arrayStart != -1) {
    try {
      final decoded = jsonDecode(cleaned.substring(arrayStart));
      if (decoded is List && decoded.isNotEmpty) {
        final first = decoded.first;
        if (first is Map) {
          final inner = parseGroundingAnswer(jsonEncode(first));
          if (inner.point != null) return inner;
        }
        final point = _pointFromList(decoded);
        if (point != null) return GroundingAnswer(point: point);
      }
    } catch (_) {}
  }

  // Broken JSON such as {"x": 59, 30} or {"x": 1146, y": 809}.
  final loose = RegExp(
          r'"x"\s*:\s*\[?\s*(-?[\d.]+)\s*,\s*(?:"?y"?\s*:\s*)?(-?[\d.]+)')
      .firstMatch(cleaned);
  if (loose != null) {
    final x = double.tryParse(loose.group(1)!);
    final y = double.tryParse(loose.group(2)!);
    if (x != null && y != null) return GroundingAnswer(point: ModelPoint(x, y));
  }

  final pointTag =
      RegExp(r'<point>\s*(-?[\d.]+)[\s,]+(-?[\d.]+)\s*</point>').firstMatch(cleaned);
  if (pointTag != null) {
    return GroundingAnswer(
        point: ModelPoint(
            double.parse(pointTag.group(1)!), double.parse(pointTag.group(2)!)));
  }

  final numbers = RegExp(r'\(\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*(?:,\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*)?\)')
      .firstMatch(cleaned);
  if (numbers != null) {
    final values = [1, 2, 3, 4]
        .map((i) => numbers.group(i))
        .whereType<String>()
        .map(double.parse)
        .toList();
    final point = _pointFromList(values);
    if (point != null) return GroundingAnswer(point: point);
  }

  return const GroundingAnswer();
}

/// Converts [point] from the model's units to screen points, clamped to the
/// screen. The screenshot sent to the model covered the whole screen.
({int x, int y}) toScreenPoint(
  ModelPoint point,
  CoordinateFormat format, {
  required int imageWidth,
  required int imageHeight,
  required int screenWidth,
  required int screenHeight,
}) {
  final (fx, fy) = switch (format) {
    CoordinateFormat.normalized1000 => (point.x / 1000, point.y / 1000),
    CoordinateFormat.pixels => (point.x / imageWidth, point.y / imageHeight),
  };
  int clamp(double v, int max) => v.round().clamp(0, math.max(0, max - 1));
  return (x: clamp(fx * screenWidth, screenWidth), y: clamp(fy * screenHeight, screenHeight));
}

/// Image size to send for a screen of [screenWidth] x [screenHeight] points:
/// about one image pixel per screen point, no wider than [maxWidth], with both
/// sides a multiple of 28 so vision models (Qwen, UI-TARS) do not resize it
/// again and shift the coordinates.
({int width, int height}) groundingImageSize(int screenWidth, int screenHeight,
    {int maxWidth = 1932}) {
  final width = math.min(screenWidth, maxWidth);
  final height = screenHeight * width / screenWidth;
  int round28(num v) => math.max(28, (v / 28).round() * 28);
  return (width: round28(width), height: round28(height));
}

Map<String, dynamic>? _firstJsonObject(String text) {
  final start = text.indexOf('{');
  if (start == -1) return null;
  var depth = 0;
  for (var i = start; i < text.length; i++) {
    if (text[i] == '{') depth++;
    if (text[i] == '}') {
      depth--;
      if (depth == 0) {
        try {
          final decoded = jsonDecode(text.substring(start, i + 1));
          return decoded is Map<String, dynamic> ? decoded : null;
        } catch (_) {
          return null;
        }
      }
    }
  }
  return null;
}

ModelPoint? _pointFromList(Object? value) {
  if (value is! List) return null;
  final numbers = value.map(_toDouble).toList();
  if (numbers.any((n) => n == null)) return null;
  if (numbers.length == 2) return ModelPoint(numbers[0]!, numbers[1]!);
  if (numbers.length == 4) {
    return ModelPoint(
        (numbers[0]! + numbers[2]!) / 2, (numbers[1]! + numbers[3]!) / 2);
  }
  return null;
}

double? _toDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}
