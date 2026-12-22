import 'config_service.dart';
import 'desktop_controller.dart';
import 'shortcuts_service.dart';

/// The tools of NextDesk's own agent: every [DesktopController] tool, plus
/// asking the user and looking up shortcuts, which only make sense in the app.
class AutomationService {
  final DesktopController controller;
  final ConfigService? config;
  final void Function(String status) onStatusUpdate;
  final Future<String> Function(String question)? onUserPrompt;

  AutomationService({
    required this.controller,
    required this.onStatusUpdate,
    this.onUserPrompt,
    this.config,
  });

  static const _agentOnly = <String, Map<String, dynamic>>{
    'get_shortcuts': {
      'description':
          'Looks up keyboard shortcuts for an app or task, e.g. "Chrome '
              'browser" or "macOS window management". Use it before '
              'falling back to the mouse.',
      'parameters': {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'}
        },
        'required': ['query'],
      },
    },
    'ask_user': {
      'description':
          'Asks the user a question and waits for the answer. Use it when the '
              'screen differs from what you expected, before anything '
              'irreversible, or when the task is unclear.',
      'parameters': {
        'type': 'object',
        'properties': {
          'question': {'type': 'string'}
        },
        'required': ['question'],
      },
    },
  };

  /// Tool definitions in the OpenAI format OpenRouter uses.
  List<Map<String, dynamic>> get toolDefinitions => [
        for (final tool in controller.tools)
          {
            'type': 'function',
            'function': {
              'name': tool.name,
              'description': tool.description,
              'parameters': tool.inputSchema,
            },
          },
        for (final entry in _agentOnly.entries)
          {
            'type': 'function',
            'function': {'name': entry.key, ...entry.value},
          },
      ];

  Future<ToolResult> execute(String name, Map<String, dynamic> args) async {
    onStatusUpdate(switch (name) {
      'find_element' => 'Looking for ${args['description']}',
      'get_shortcuts' => 'Looking up shortcuts for ${args['query']}',
      'ask_user' => 'Waiting for your answer',
      _ => 'Running $name',
    });
    switch (name) {
      case 'get_shortcuts':
        return _getShortcuts(args['query']?.toString() ?? '');
      case 'ask_user':
        return _askUser(args['question']?.toString() ?? '');
      default:
        return controller.callTool(name, args, source: 'agent');
    }
  }

  Future<ToolResult> _getShortcuts(String query) async {
    final result =
        await ShortcutsService.getShortcuts(query: query, config: config);
    if (result['success'] != true) return ToolResult(result);
    final shortcuts = result['shortcuts'] as List;
    return ToolResult({
      'success': true,
      'message': 'Found ${shortcuts.length} shortcuts',
      'shortcuts': [
        for (final s in shortcuts)
          '${s['description']}: ${s['keys']}'
              '${s['example'] != null ? ' (${s['example']})' : ''}'
      ],
    });
  }

  Future<ToolResult> _askUser(String question) async {
    if (onUserPrompt == null) {
      return ToolResult.error('Asking the user is not available');
    }
    final answer = await onUserPrompt!(question);
    return ToolResult({
      'success': true,
      'message': 'User answered',
      'question': question,
      'user_response': answer,
    });
  }
}
