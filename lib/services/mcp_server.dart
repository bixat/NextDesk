import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../config/app_config.dart';
import 'desktop_controller.dart';

const _supportedProtocolVersions = ['2025-06-18', '2025-03-26', '2024-11-05'];

const _serverInstructions = '''
NextDesk controls this Mac's keyboard, mouse and screen.
Coordinates are screen points with 0,0 at the top-left of the main display.
Prefer keyboard shortcuts (press_keys) when you know them. To click something,
use get_ui_tree for standard apps or find_element for anything else, then click
with the returned x,y; or call click with "element" to do both. Take a
screenshot after important actions to check the result. If a tool says control
is paused, stop and tell the user.

The user may be using the computer at the same time. Prefer background mode:
pass "app" (the app's name) to get_ui_tree, find_element, click, type_text and
press_keys to work in that app without moving the user's pointer or bringing
the app forward. Use it for standard controls; for custom-drawn apps leave out
"app", and NextDesk waits until the user pauses before taking the mouse.''';

/// Answers MCP JSON-RPC messages. Kept apart from the HTTP server so it can be
/// tested without sockets.
class McpHandler {
  final List<DesktopTool> Function() listTools;
  final Future<ToolResult> Function(
      String name, Map<String, dynamic> args, String client) callTool;
  final String serverVersion;

  /// Client names by session id, for the activity log.
  final Map<String, String> _clients = {};

  McpHandler({
    required this.listTools,
    required this.callTool,
    this.serverVersion = AppConfig.version,
  });

  String clientName(String? sessionId) =>
      (sessionId == null ? null : _clients[sessionId]) ?? 'mcp';

  void endSession(String sessionId) => _clients.remove(sessionId);

  /// Handles one message. Returns null for notifications, which get no reply.
  Future<Map<String, dynamic>?> handle(Map<String, dynamic> message,
      {String? sessionId, void Function(String sessionId)? onNewSession}) async {
    final id = message['id'];
    final method = message['method'];
    final isNotification = !message.containsKey('id');
    if (method is! String) {
      return isNotification ? null : _error(id, -32600, 'Invalid request');
    }
    if (isNotification) return null;

    final params = message['params'] is Map
        ? Map<String, dynamic>.from(message['params'] as Map)
        : <String, dynamic>{};

    switch (method) {
      case 'initialize':
        final requested = params['protocolVersion'] as String?;
        final version = _supportedProtocolVersions.contains(requested)
            ? requested!
            : _supportedProtocolVersions.first;
        final newSession = _newSessionId();
        final info = params['clientInfo'];
        _clients[newSession] =
            info is Map ? (info['name']?.toString() ?? 'mcp') : 'mcp';
        onNewSession?.call(newSession);
        return _result(id, {
          'protocolVersion': version,
          'capabilities': {
            'tools': {'listChanged': false},
          },
          'serverInfo': {'name': 'nextdesk', 'version': serverVersion},
          'instructions': _serverInstructions,
        });

      case 'ping':
        return _result(id, {});

      case 'tools/list':
        return _result(id, {
          'tools': [
            for (final tool in listTools())
              {
                'name': tool.name,
                'description': tool.description,
                'inputSchema': tool.inputSchema,
                'annotations': {
                  'readOnlyHint': !tool.acts,
                  'destructiveHint': tool.acts,
                  'openWorldHint': false,
                },
              }
          ],
        });

      case 'tools/call':
        final name = params['name'];
        if (name is! String) return _error(id, -32602, 'Missing tool name');
        if (!listTools().any((t) => t.name == name)) {
          return _error(id, -32602, 'Unknown tool: $name');
        }
        final args = params['arguments'] is Map
            ? Map<String, dynamic>.from(params['arguments'] as Map)
            : <String, dynamic>{};
        final result = await callTool(name, args, clientName(sessionId));
        return _result(id, {
          'content': [
            {'type': 'text', 'text': jsonEncode(result.data)},
            if (result.image != null)
              {
                'type': 'image',
                'data': base64Encode(result.image!),
                'mimeType': result.imageMimeType,
              },
          ],
          'isError': result.isError,
        });

      default:
        return _error(id, -32601, 'Method not found: $method');
    }
  }

  static String _newSessionId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static Map<String, dynamic> _result(Object? id, Map<String, dynamic> result) =>
      {'jsonrpc': '2.0', 'id': id, 'result': result};

  static Map<String, dynamic> _error(Object? id, int code, String message) => {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message},
      };
}

/// MCP server on 127.0.0.1 (Streamable HTTP transport, JSON responses).
/// Every request needs `Authorization: Bearer <token>`.
class McpServer extends ChangeNotifier {
  final DesktopController controller;
  late final McpHandler _handler = McpHandler(
    listTools: () => controller.tools,
    callTool: (name, args, client) =>
        controller.callTool(name, args, source: client),
  );

  HttpServer? _server;
  String _token = '';
  String? lastError;
  final Set<String> connectedClients = {};

  McpServer({required this.controller});

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  String get url => 'http://127.0.0.1:${port ?? 0}/mcp';

  Future<void> start({required int port, required String token}) async {
    await stop();
    _token = token;
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      lastError = null;
      _server!.listen(_onRequest, onError: (Object e) {
        lastError = e.toString();
        notifyListeners();
      });
    } on SocketException catch (e) {
      _server = null;
      lastError = 'Could not listen on port $port: ${e.osError?.message ?? e.message}';
    }
    notifyListeners();
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    connectedClients.clear();
    await server?.close(force: true);
    notifyListeners();
  }

  Future<void> _onRequest(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.uri.path != '/mcp') {
        return await _send(response, HttpStatus.notFound, {'error': 'Use /mcp'});
      }
      // Reject pages in a browser reaching the server (DNS rebinding).
      final origin = request.headers.value('origin');
      if (origin != null && !_isLocalOrigin(origin)) {
        return await _send(response, HttpStatus.forbidden, {'error': 'Origin not allowed'});
      }
      if (!_authorized(request)) {
        response.headers.set('WWW-Authenticate', 'Bearer');
        return await _send(response, HttpStatus.unauthorized,
            {'error': 'Missing or wrong token. Copy it from NextDesk > Agent connection.'});
      }

      final sessionId = request.headers.value('mcp-session-id');
      switch (request.method) {
        case 'POST':
          break;
        case 'DELETE':
          if (sessionId != null) {
            connectedClients.remove(_handler.clientName(sessionId));
            _handler.endSession(sessionId);
            notifyListeners();
          }
          return await _send(response, HttpStatus.ok, null);
        default:
          // No server-initiated stream: this server only answers requests.
          response.headers.set('Allow', 'POST, DELETE');
          return await _send(response, HttpStatus.methodNotAllowed, null);
      }

      final body = await utf8.decoder.bind(request).join();
      final Object? decoded;
      try {
        decoded = jsonDecode(body);
      } catch (_) {
        return await _send(response, HttpStatus.badRequest, {
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32700, 'message': 'Parse error'},
        });
      }

      String? newSession;
      Future<Map<String, dynamic>?> handleOne(Object? message) async {
        if (message is! Map) {
          return {
            'jsonrpc': '2.0',
            'id': null,
            'error': {'code': -32600, 'message': 'Invalid request'},
          };
        }
        return _handler.handle(Map<String, dynamic>.from(message),
            sessionId: sessionId, onNewSession: (id) => newSession = id);
      }

      final Object? reply;
      if (decoded is List) {
        final replies = <Map<String, dynamic>>[];
        for (final message in decoded) {
          final r = await handleOne(message);
          if (r != null) replies.add(r);
        }
        reply = replies.isEmpty ? null : replies;
      } else {
        reply = await handleOne(decoded);
      }

      if (newSession != null) {
        response.headers.set('Mcp-Session-Id', newSession!);
        connectedClients.add(_handler.clientName(newSession));
        notifyListeners();
      }
      if (reply == null) return await _send(response, HttpStatus.accepted, null);
      return await _send(response, HttpStatus.ok, reply);
    } catch (e) {
      debugPrint('MCP request failed: $e');
      try {
        await _send(response, HttpStatus.internalServerError, {'error': '$e'});
      } catch (_) {}
    }
  }

  bool _authorized(HttpRequest request) {
    if (_token.isEmpty) return false;
    final header = request.headers.value('authorization') ?? '';
    final given = header.startsWith('Bearer ')
        ? header.substring(7).trim()
        : request.uri.queryParameters['token'] ?? '';
    return _constantTimeEquals(given, _token);
  }

  static bool _isLocalOrigin(String origin) {
    final host = Uri.tryParse(origin)?.host ?? '';
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static Future<void> _send(HttpResponse response, int status, Object? body) async {
    response.statusCode = status;
    if (body != null) {
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(body));
    }
    await response.close();
  }
}
