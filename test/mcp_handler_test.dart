import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextdesk/services/desktop_controller.dart';
import 'package:nextdesk/services/mcp_server.dart';

void main() {
  final calls = <(String, Map<String, dynamic>, String)>[];
  final tools = [
    DesktopTool(
      name: 'screenshot',
      acts: false,
      description: 'Takes a screenshot',
      inputSchema: const {'type': 'object', 'properties': {}},
      run: (_) async => ToolResult({'success': true},
          image: Uint8List.fromList([1, 2, 3])),
    ),
    DesktopTool(
      name: 'click',
      description: 'Clicks',
      inputSchema: const {'type': 'object', 'properties': {}},
      run: (_) async => ToolResult.error('Desktop control is paused'),
    ),
  ];
  late McpHandler handler;

  setUp(() {
    calls.clear();
    handler = McpHandler(
      listTools: () => tools,
      callTool: (name, args, client) {
        calls.add((name, args, client));
        return tools.firstWhere((t) => t.name == name).run(args);
      },
    );
  });

  Future<Map<String, dynamic>?> send(String method,
          [Map<String, dynamic>? params, String? session]) =>
      handler.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': method,
        if (params != null) 'params': params,
      }, sessionId: session);

  test('initialize negotiates the protocol and opens a session', () async {
    String? session;
    final reply = await handler.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2025-03-26',
        'clientInfo': {'name': 'claude-code', 'version': '2'},
      },
    }, onNewSession: (id) => session = id);
    expect(reply!['result']['protocolVersion'], '2025-03-26');
    expect(reply['result']['capabilities']['tools'], isNotNull);
    expect(session, isNotNull);
    expect(handler.clientName(session), 'claude-code');
  });

  test('unknown protocol versions get the newest supported one', () async {
    final reply = await send('initialize', {'protocolVersion': '1999-01-01'});
    expect(reply!['result']['protocolVersion'], '2025-06-18');
  });

  test('notifications get no reply', () async {
    final reply = await handler
        .handle({'jsonrpc': '2.0', 'method': 'notifications/initialized'});
    expect(reply, isNull);
  });

  test('tools/list marks read-only tools', () async {
    final reply = await send('tools/list');
    final listed = reply!['result']['tools'] as List;
    expect(listed.map((t) => t['name']), ['screenshot', 'click']);
    expect(listed.first['annotations']['readOnlyHint'], true);
    expect(listed.last['annotations']['readOnlyHint'], false);
  });

  test('tools/call returns text and image content', () async {
    final reply = await send('tools/call', {'name': 'screenshot', 'arguments': {}});
    final content = reply!['result']['content'] as List;
    expect(content.first['type'], 'text');
    expect(content.last['type'], 'image');
    expect(content.last['data'], 'AQID');
    expect(reply['result']['isError'], false);
    expect(calls.single.$3, 'mcp');
  });

  test('tool failures are results with isError, not protocol errors', () async {
    final reply = await send('tools/call', {'name': 'click'});
    expect(reply!['result']['isError'], true);
  });

  test('unknown tools and methods are protocol errors', () async {
    expect((await send('tools/call', {'name': 'format_disk'}))!['error']['code'],
        -32602);
    expect((await send('resources/list'))!['error']['code'], -32601);
  });
}
