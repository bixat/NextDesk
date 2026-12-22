import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../models/detection_result.dart';
import 'config_service.dart';
import 'grounding.dart';
import 'screen_capture_service.dart';

/// Finds UI elements in a screenshot with a grounding model on OpenRouter and
/// returns their position in screen points, ready for the mouse.
class VisionService {
  static const String _openRouterApiUrl =
      'https://openrouter.ai/api/v1/chat/completions';

  static Future<DetectionResult> detectElementPosition(
    ScreenFrame frame,
    String elementDescription,
    ConfigService? config,
  ) async {
    final apiKey = config?.openRouterApiKey ?? AppConfig.openRouterApiKey;
    if (apiKey.isEmpty) {
      return DetectionResult.error('OpenRouter API key is not configured');
    }
    final model = config?.groundingModel ?? GroundingModel.defaultModel;

    final prompt = buildGroundingPrompt(elementDescription, model,
        imageWidth: frame.imageWidth, imageHeight: frame.imageHeight);

    final http.Response response;
    try {
      response = await http
          .post(
            Uri.parse(_openRouterApiUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
              'HTTP-Referer': 'https://bixat.dev/products/nextdesk',
              'X-Title': 'NextDesk',
            },
            body: jsonEncode({
              'model': model.id,
              'temperature': 0,
              'max_tokens': 300,
              'messages': [
                {
                  'role': 'user',
                  'content': [
                    {
                      'type': 'image_url',
                      'image_url': {
                        'url': 'data:image/png;base64,${base64Encode(frame.png)}'
                      }
                    },
                    {'type': 'text', 'text': prompt},
                  ]
                }
              ],
            }),
          )
          .timeout(const Duration(seconds: 60));
    } catch (e) {
      return DetectionResult.error('Vision request failed: $e');
    }

    if (response.statusCode != 200) {
      return DetectionResult.error(
          'Vision model ${model.id} returned ${response.statusCode}: ${response.body}');
    }

    final String content;
    try {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      content = (data['choices'] as List).first['message']['content'] as String;
    } catch (_) {
      return DetectionResult.error(
          'Vision model ${model.id} sent an unexpected response: ${response.body}');
    }

    final answer = parseGroundingAnswer(content);
    if (answer.point == null) {
      return DetectionResult(
        status: 'not_found',
        screenshotDescription: answer.description,
        errorMessage:
            'Element "$elementDescription" was not found on screen. Model said: $content',
        model: model.id,
      );
    }

    final point = toScreenPoint(
      answer.point!,
      model.format,
      imageWidth: frame.imageWidth,
      imageHeight: frame.imageHeight,
      screenWidth: frame.screenWidth,
      screenHeight: frame.screenHeight,
    );
    return DetectionResult(
      status: 'success',
      x: point.x,
      y: point.y,
      screenshotDescription: answer.description,
      model: model.id,
    );
  }
}
