import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import 'config_service.dart';
import 'desktop_controller.dart';

class OpenRouterService {
  static const String _baseUrl =
      'https://openrouter.ai/api/v1/chat/completions';
  final String apiKey;
  final String model;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $apiKey',
        'HTTP-Referer': 'https://bixat.dev/products/nextdesk',
        'X-Title': 'NextDesk',
      };

  OpenRouterService({required this.apiKey, required this.model});

  static OpenRouterService? initialize(ConfigService? config) {
    final apiKey = config?.openRouterApiKey ?? AppConfig.openRouterApiKey;
    if (apiKey.isEmpty) return null;
    return OpenRouterService(
      apiKey: apiKey,
      model: config?.agentModel ?? ConfigService.defaultAgentModel,
    );
  }

  OpenRouterChatSession startChat(
          {required String systemPrompt,
          required List<Map<String, dynamic>> tools}) =>
      OpenRouterChatSession(
        service: this,
        tools: tools,
        history: [
          {'role': 'system', 'content': systemPrompt}
        ],
      );

  static String getReActSystemPrompt() {
    final os = Platform.operatingSystem;
    return '''
You are NextDesk, an agent that completes tasks on the user's computer ($os) by
controlling the keyboard, mouse and screen. Work step by step: before each
action, write one short line starting with "THOUGHT:" saying what you will do
and why, then call one or more tools.

HOW TO ACT
1. Keyboard first. Shortcuts are faster and more reliable than clicking. Use
   press_keys for known shortcuts and get_shortcuts when unsure. To open an
   app: press_keys ["cmd","space"], type_text the app name, press_keys ["enter"].
2. To click something, prefer click with "element" (it finds the element for
   you), or get_ui_tree / find_element first and then click with x,y.
   Coordinates are screen points; use the numbers tools give you, never
   measure them from a screenshot.
3. After important steps, take a screenshot to check the result. You will see
   the image in the next message.
4. Use wait (0.5 to 2 s) after opening apps or pages.
5. If the screen is not what you expected, or before anything that deletes,
   sends, buys or cannot be undone, call ask_user.
6. If a tool says control is paused, stop and say so.

FINISHING
When the task is done, reply with a line containing "TASK COMPLETE" and a
one-sentence summary, without calling more tools. If it cannot be done, reply
with "TASK FAILED" and the reason.

COMMON SHORTCUTS
${_commonShortcuts(os)}''';
  }

  static String _commonShortcuts(String os) {
    if (os == 'macos') {
      return '''
Spotlight [cmd,space] · switch app [cmd,tab] · close window [cmd,w] ·
quit [cmd,q] · new window [cmd,n] · new tab [cmd,t] · address bar [cmd,l] ·
copy/paste/cut [cmd,c]/[cmd,v]/[cmd,x] · undo/redo [cmd,z]/[cmd,shift,z] ·
select all [cmd,a] · find [cmd,f] · save [cmd,s] · reload [cmd,r] ·
delete word [alt,delete] · line start/end [cmd,arrowLeft]/[cmd,arrowRight] ·
VS Code palette [cmd,shift,p]''';
    }
    return '''
search [cmd] · switch app [alt,tab] · close window [alt,f4] ·
copy/paste/cut [ctrl,c]/[ctrl,v]/[ctrl,x] · undo/redo [ctrl,z]/[ctrl,y] ·
select all [ctrl,a] · find [ctrl,f] · save [ctrl,s] · new tab [ctrl,t] ·
address bar [ctrl,l]''';
  }
}

class OpenRouterChatSession {
  final OpenRouterService service;
  final List<Map<String, dynamic>> history;
  final List<Map<String, dynamic>> tools;

  /// Screenshots older than this many messages are replaced with a note, so
  /// a long task does not resend every image.
  static const _keepImages = 2;

  OpenRouterChatSession({
    required this.service,
    required this.history,
    required this.tools,
  });

  Future<OpenRouterResponse> sendMessage(String text) {
    history.add({'role': 'user', 'content': text});
    return _sendRequest();
  }

  /// Sends the results of the assistant's tool calls, matched by call id.
  /// Screenshots go in a following user message, since most models do not
  /// accept images inside tool results.
  Future<OpenRouterResponse> sendToolResults(
      List<(OpenRouterFunctionCall, ToolResult)> results) {
    final images = <Map<String, dynamic>>[];
    for (final (call, result) in results) {
      history.add({
        'role': 'tool',
        'tool_call_id': call.id,
        'content': jsonEncode(result.data),
      });
      if (result.image != null) {
        images.add({
          'type': 'image_url',
          'image_url': {
            'url':
                'data:${result.imageMimeType};base64,${base64Encode(result.image!)}'
          },
        });
      }
    }
    if (images.isNotEmpty) {
      _dropOldImages();
      history.add({
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'Screenshot from your last tool call:'},
          ...images,
        ],
      });
    }
    return _sendRequest();
  }

  void _dropOldImages() {
    var seen = 0;
    for (var i = history.length - 1; i >= 0; i--) {
      final content = history[i]['content'];
      if (content is! List) continue;
      if (!content.any((part) => part is Map && part['type'] == 'image_url')) {
        continue;
      }
      seen++;
      if (seen >= _keepImages) {
        history[i] = {
          'role': history[i]['role'],
          'content': '[An earlier screenshot was here]',
        };
      }
    }
  }

  Future<OpenRouterResponse> _sendRequest() async {
    final response = await http
        .post(
          Uri.parse(OpenRouterService._baseUrl),
          headers: service._headers,
          body: jsonEncode({
            'model': service.model,
            'messages': history,
            'tools': tools,
          }),
        )
        .timeout(const Duration(seconds: 120));

    if (response.statusCode != 200) {
      throw Exception(
          'OpenRouter error ${response.statusCode}: ${response.body}');
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    if (data['error'] != null) {
      throw Exception('OpenRouter error: ${data['error']}');
    }
    final message =
        Map<String, dynamic>.from((data['choices'] as List).first['message']);
    history.add(message);

    final calls = <OpenRouterFunctionCall>[];
    for (final toolCall in (message['tool_calls'] as List? ?? [])) {
      final function = toolCall['function'];
      final rawArgs = function['arguments'];
      Map<String, dynamic> args;
      try {
        final decoded = rawArgs is String && rawArgs.trim().isNotEmpty
            ? jsonDecode(rawArgs)
            : rawArgs;
        args = decoded is Map ? Map<String, dynamic>.from(decoded) : {};
      } catch (_) {
        args = {};
      }
      calls.add(OpenRouterFunctionCall(
        name: function['name'] as String,
        args: args,
        id: toolCall['id'] as String,
      ));
    }

    return OpenRouterResponse(
      text: message['content'] is String ? message['content'] as String : null,
      functionCalls: calls,
    );
  }
}

class OpenRouterResponse {
  final String? text;
  final List<OpenRouterFunctionCall> functionCalls;

  OpenRouterResponse({this.text, required this.functionCalls});
}

class OpenRouterFunctionCall {
  final String name;
  final Map<String, dynamic> args;
  final String id;

  OpenRouterFunctionCall(
      {required this.name, required this.args, required this.id});

  Map<String, dynamic> toJson() => {'name': name, 'args': args, 'id': id};
}
