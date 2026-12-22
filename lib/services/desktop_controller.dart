import 'dart:async';
import 'dart:convert';
import 'package:bixat_key_mouse/bixat_key_mouse.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/detection_result.dart';
import 'app_rules.dart';
import 'config_service.dart';
import 'element_matcher.dart';
import 'key_names.dart';
import 'native_bridge.dart';
import 'screen_capture_service.dart';
import 'vision_service.dart';

/// What a tool returns: JSON-able [data], and optionally a screenshot.
class ToolResult {
  final Map<String, dynamic> data;
  final Uint8List? image;
  final String imageMimeType;

  const ToolResult(this.data, {this.image, this.imageMimeType = 'image/jpeg'});

  factory ToolResult.error(String message) =>
      ToolResult({'success': false, 'message': message});

  bool get isError => data['success'] == false;
}

/// A desktop action that the built-in agent and connected MCP agents can call.
class DesktopTool {
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  /// Tools that only look (screenshots, the UI tree) still work while control
  /// is paused; tools that act do not.
  final bool acts;
  final Future<ToolResult> Function(Map<String, dynamic> args) run;

  const DesktopTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.run,
    this.acts = true,
  });
}

/// One line of the activity log.
class ActivityEntry {
  final DateTime time;

  /// `agent` for the built-in agent, or the MCP client's name.
  final String source;
  final String tool;
  final Map<String, dynamic> args;
  final bool success;
  final String message;

  ActivityEntry({
    required this.source,
    required this.tool,
    required this.args,
    required this.success,
    required this.message,
  }) : time = DateTime.now();
}

/// An action waiting for the user's approval.
class ApprovalRequest {
  final AppInfo app;
  final String tool;

  /// What will happen, e.g. `Type "Hello"`.
  final String action;
  final String source;

  const ApprovalRequest({
    required this.app,
    required this.tool,
    required this.action,
    required this.source,
  });
}

enum ApprovalDecision { once, forTenMinutes, deny }

/// Thrown inside a tool when the app rules or the user refuse the action.
class ActionRefused implements Exception {
  final String message;
  const ActionRefused(this.message);
}

/// Controls the keyboard, mouse and screen. Every action goes through
/// [callTool], which records it in [activity] and refuses to act while
/// [isPaused] is set (the stop button).
class DesktopController extends ChangeNotifier {
  final ConfigService? config;
  final ScreenCaptureService _capture = ScreenCaptureService();
  final List<ActivityEntry> activity = [];
  static const _maxActivity = 500;

  bool _paused = false;
  bool get isPaused => _paused;

  /// Shows an approval dialog; set by the UI. Without it, "ask" means refuse.
  Future<ApprovalDecision> Function(ApprovalRequest request)? onApprovalNeeded;

  /// Apps approved for a while: app key -> expiry.
  final Map<String, DateTime> _grants = {};
  Future<void> _approvalQueue = Future.value();
  String _currentSource = 'agent';

  static const _selfBundleId = 'com.bixat.nextdesk';
  static const _grantDuration = Duration(minutes: 10);

  /// Latest screenshot, for the app's preview.
  ScreenFrame? get lastFrame => _capture.lastFrame;

  late final List<DesktopTool> tools = _buildTools();

  DesktopController({this.config});

  /// The stop button: refuse every action until [resume] is called.
  void pause() {
    _paused = true;
    _grants.clear();
    // Let go of anything a tool left held down.
    for (final button in [MouseButton.left, MouseButton.right]) {
      try {
        BixatKeyMouse.pressMouseButton(
            button: button, direction: Direction.release);
      } catch (_) {}
    }
    notifyListeners();
  }

  void resume() {
    _paused = false;
    notifyListeners();
  }

  void clearActivity() {
    activity.clear();
    notifyListeners();
  }

  DesktopTool? tool(String name) {
    for (final t in tools) {
      if (t.name == name) return t;
    }
    return null;
  }

  Future<ToolResult> callTool(String name, Map<String, dynamic> args,
      {String source = 'agent'}) async {
    final t = tool(name);
    ToolResult result;
    if (t == null) {
      result = ToolResult.error('Unknown tool: $name');
    } else if (t.acts && _paused) {
      result = ToolResult.error(
          'Desktop control is paused by the user in NextDesk. Do not retry; '
          'tell the user and wait for them to resume it.');
    } else {
      _currentSource = source;
      try {
        result = await t.run(args);
      } on ActionRefused catch (e) {
        result = ToolResult.error(e.message);
      } on BixatKeyMouseException catch (e) {
        result = ToolResult.error(
            '${e.message}. If this is a permission problem, grant NextDesk '
            'Accessibility access in System Settings > Privacy & Security.');
      } on PlatformException catch (e) {
        result = ToolResult.error(e.message ?? e.code);
      } on ArgumentError catch (e) {
        result = ToolResult.error(e.message.toString());
      } catch (e) {
        result = ToolResult.error('$name failed: $e');
      }
    }

    activity.add(ActivityEntry(
      source: source,
      tool: name,
      args: args,
      success: !result.isError,
      message: result.data['message']?.toString() ?? '',
    ));
    if (activity.length > _maxActivity) activity.removeAt(0);
    notifyListeners();
    return result;
  }

  // ------------------------------------------------------------ app rules

  /// Checks the app rules for an action about to happen in the app under
  /// [x],[y] (clicks) or the frontmost app (keys). Asks the user when the
  /// rule says so. Throws [ActionRefused] when the action may not happen.
  Future<void> _checkApp(String tool, String action, {int? x, int? y}) async {
    // Every way this can go wrong refuses the action: a check that fails
    // open would let input reach apps the user wanted protected.
    List<AppInfo> targets;
    try {
      targets = x != null && y != null
          ? [await NativeBridge.appAtPoint(x, y)]
          : await NativeBridge.keyboardTargets();
    } catch (e) {
      throw ActionRefused('Could not tell which app would receive this '
          'action ($e), so it was not performed.');
    }
    targets = targets.where((a) => a.isKnown).toList();
    debugPrint('[rules] $tool targets: '
        '${targets.map((a) => '${a.name} (${a.bundleId})').join(', ')}');
    if (targets.isEmpty) {
      throw const ActionRefused('Could not tell which app would receive this '
          'action, so it was not performed.');
    }
    if (targets.any((a) => a.bundleId == _selfBundleId)) {
      // Agents must not drive NextDesk itself (its approve and resume
      // buttons), and keys sent while NextDesk is in front land there.
      throw const ActionRefused(
          'NextDesk is in front, and agents may not control NextDesk itself. '
          'Switch to the target app first, e.g. open it with Spotlight from '
          'a click on the desktop, or ask the user to switch.');
    }

    final rules = config?.appRules ?? AppRules.defaults;
    AppInfo app = targets.first;
    var policy = AppPolicy.allow;
    for (final target in targets) {
      final p = rules.policyFor(name: target.name, bundleId: target.bundleId);
      if (AppRules.strictest([policy, p]) != policy) {
        policy = p;
        app = target;
      }
    }
    debugPrint('[rules] $tool -> ${app.name}: ${policy.name}');
    switch (policy) {
      case AppPolicy.allow:
        return;
      case AppPolicy.block:
        throw ActionRefused(
            'The user does not allow agents to act in ${app.name}. Do not '
            'retry; tell the user.');
      case AppPolicy.ask:
        break;
    }

    // Serialise dialogs so parallel calls do not stack them.
    final previous = _approvalQueue;
    final done = Completer<void>();
    _approvalQueue = done.future;
    await previous;
    try {
      final key = app.bundleId.isNotEmpty ? app.bundleId : app.name;
      final grant = _grants[key];
      if (grant != null && grant.isAfter(DateTime.now())) return;

      final ask = onApprovalNeeded;
      if (ask == null) {
        throw ActionRefused('${app.name} needs the user\'s approval, and '
            'NextDesk cannot ask right now.');
      }
      await NativeBridge.activateSelf();
      final decision = await ask(ApprovalRequest(
        app: app,
        tool: tool,
        action: action,
        source: _currentSource,
      )).timeout(const Duration(seconds: 90),
          onTimeout: () => ApprovalDecision.deny);

      debugPrint('[rules] ${app.name}: user chose ${decision.name}');
      // Whatever the answer, hand focus back to the app the user was in;
      // NextDesk only came forward to ask.
      await NativeBridge.activateApp(app.pid);
      if (decision == ApprovalDecision.deny) {
        throw ActionRefused('The user declined: $action in ${app.name}. '
            'Do not retry this action; ask the user what to do instead.');
      }
      if (_paused) throw const ActionRefused('Desktop control is paused');
      if (decision == ApprovalDecision.forTenMinutes) {
        _grants[key] = DateTime.now().add(_grantDuration);
      }
      // Make sure the input will really land in the approved app.
      await Future.delayed(const Duration(milliseconds: 350));
      final now = x != null && y != null
          ? [await NativeBridge.appAtPoint(x, y)]
          : await NativeBridge.keyboardTargets();
      if (now.isEmpty || now.any((a) => a.pid != app.pid)) {
        throw ActionRefused('After approval, ${app.name} could not be brought '
            'back to the front (now: ${now.map((a) => a.name).join(', ')}), '
            'so the action was not performed. Try again.');
      }
    } finally {
      done.complete();
    }
  }

  static String _quote(String text) {
    final oneLine = text.replaceAll('\n', '⏎');
    return oneLine.length > 160 ? '"${oneLine.substring(0, 157)}..."' : '"$oneLine"';
  }

  // ---------------------------------------------------------------- actions

  Future<ToolResult> _screenshot(Map<String, dynamic> args) async {
    final frame = await _capture.capture(
        jpegQuality: config?.screenshotQuality ?? 0.8);
    return ToolResult({
      'success': true,
      'message': 'Screenshot of the main display',
      'screen': {'width': frame.screenWidth, 'height': frame.screenHeight},
      'note': 'The image is scaled; use find_element or get_ui_tree for '
          'click coordinates rather than measuring the image.',
    }, image: frame.jpeg);
  }

  Future<ToolResult> _getUiTree(Map<String, dynamic> args) async {
    final max = (args['max_elements'] as num?)?.toInt() ?? 200;
    final tree = await NativeBridge.getUiTree(maxElements: max.clamp(10, 600));
    final filter = (args['filter'] as String?)?.toLowerCase().trim();
    final elements = filter == null || filter.isEmpty
        ? tree.elements
        : tree.elements
            .where((e) =>
                e.label.toLowerCase().contains(filter) ||
                e.role.toLowerCase().contains(filter))
            .toList();
    return ToolResult({
      'success': true,
      'message': '${elements.length} elements in ${tree.app}',
      'app': tree.app,
      'window': tree.window,
      'truncated': tree.truncated,
      'note': 'x and y are the centre of each element in screen points; '
          'pass them straight to click.',
      // Compact rows keep the response small for the model.
      'elements': [
        for (final e in elements)
          '${e.id} ${e.role} "${e.label}" @${e.x},${e.y} ${e.width}x${e.height}'
      ],
    });
  }

  /// Finds [description] in the UI tree, then with the vision model.
  Future<DetectionResult> findElement(String description) async {
    try {
      final permissions = await NativeBridge.checkPermissions();
      if (permissions.accessibility) {
        final tree = await NativeBridge.getUiTree(maxElements: 600);
        final match = matchUiElement(description, tree.elements);
        if (match != null) {
          return DetectionResult(
            status: 'success',
            x: match.x,
            y: match.y,
            screenshotDescription: '${match.role} "${match.label}" in ${tree.app}',
            model: 'accessibility',
          );
        }
      }
    } catch (e) {
      debugPrint('UI tree lookup failed, using vision: $e');
    }

    final frame = await _capture.capture(
        jpegQuality: config?.screenshotQuality ?? 0.8);
    return VisionService.detectElementPosition(frame, description, config);
  }

  Future<ToolResult> _findElement(Map<String, dynamic> args) async {
    final description = _requireString(args, 'description');
    final result = await findElement(description);
    if (!result.isSuccess) {
      return ToolResult({
        'success': false,
        'message': result.errorMessage ?? 'Element not found',
        if (result.screenshotDescription != null)
          'seen': result.screenshotDescription,
      });
    }
    return ToolResult({
      'success': true,
      'message': 'Found "$description" at (${result.x}, ${result.y})',
      'x': result.x,
      'y': result.y,
      'source': result.model,
      if (result.screenshotDescription != null)
        'seen': result.screenshotDescription,
    });
  }

  Future<ToolResult> _click(Map<String, dynamic> args) async {
    int? x = (args['x'] as num?)?.round();
    int? y = (args['y'] as num?)?.round();
    final element = (args['element'] as String?)?.trim();
    String? seen;
    if ((x == null || y == null) && element != null && element.isNotEmpty) {
      final found = await findElement(element);
      if (!found.isSuccess) {
        return ToolResult({
          'success': false,
          'message': found.errorMessage ?? 'Could not find "$element"',
          if (found.screenshotDescription != null)
            'seen': found.screenshotDescription,
        });
      }
      x = found.x;
      y = found.y;
      seen = found.screenshotDescription;
      if (_paused) return ToolResult.error('Desktop control is paused');
    }

    final button = switch ((args['button'] as String? ?? 'left').toLowerCase()) {
      'right' => MouseButton.right,
      'middle' => MouseButton.middle,
      _ => MouseButton.left,
    };
    final clicks = ((args['clicks'] as num?)?.toInt() ?? 1).clamp(1, 3);

    final what = '${clicks == 2 ? 'Double-click' : clicks > 2 ? 'Triple-click' : button == MouseButton.right ? 'Right-click' : 'Click'}'
        '${element != null && element.isNotEmpty ? ' on ${_quote(element)}' : ''}'
        '${x != null ? ' at ($x, $y)' : ''}';
    await _checkApp('click', what, x: x, y: y);

    if (x != null && y != null) {
      BixatKeyMouse.moveMouse(x: x, y: y);
      // Give the target app a moment to register the hover.
      await Future.delayed(const Duration(milliseconds: 60));
    }
    for (var i = 0; i < clicks; i++) {
      BixatKeyMouse.pressMouseButton(button: button, direction: Direction.click);
      if (i < clicks - 1) await Future.delayed(const Duration(milliseconds: 40));
    }
    final where = x != null ? ' at ($x, $y)' : ' at the current position';
    return ToolResult({
      'success': true,
      'message': '${clicks > 1 ? '$clicks× ' : ''}${button.name} click$where',
      if (x != null) 'x': x,
      if (y != null) 'y': y,
      if (seen != null) 'clicked': seen,
    });
  }

  Future<ToolResult> _moveMouse(Map<String, dynamic> args) async {
    final x = _requireNum(args, 'x').round();
    final y = _requireNum(args, 'y').round();
    BixatKeyMouse.moveMouse(x: x, y: y);
    return ToolResult(
        {'success': true, 'message': 'Mouse moved to ($x, $y)', 'x': x, 'y': y});
  }

  Future<ToolResult> _drag(Map<String, dynamic> args) async {
    final fromX = _requireNum(args, 'from_x').round();
    final fromY = _requireNum(args, 'from_y').round();
    final toX = _requireNum(args, 'to_x').round();
    final toY = _requireNum(args, 'to_y').round();
    await _checkApp('drag', 'Drag from ($fromX, $fromY) to ($toX, $toY)',
        x: fromX, y: fromY);
    BixatKeyMouse.moveMouse(x: fromX, y: fromY);
    await Future.delayed(const Duration(milliseconds: 60));
    BixatKeyMouse.pressMouseButton(
        button: MouseButton.left, direction: Direction.press);
    try {
      const steps = 12;
      for (var i = 1; i <= steps; i++) {
        BixatKeyMouse.moveMouse(
          x: fromX + (toX - fromX) * i ~/ steps,
          y: fromY + (toY - fromY) * i ~/ steps,
        );
        await Future.delayed(const Duration(milliseconds: 16));
      }
    } finally {
      BixatKeyMouse.pressMouseButton(
          button: MouseButton.left, direction: Direction.release);
    }
    return ToolResult({
      'success': true,
      'message': 'Dragged from ($fromX, $fromY) to ($toX, $toY)'
    });
  }

  Future<ToolResult> _scroll(Map<String, dynamic> args) async {
    final direction = (args['direction'] as String? ?? 'down').toLowerCase();
    final amount = ((args['amount'] as num?)?.toInt() ?? 3).clamp(1, 50);
    final x = (args['x'] as num?)?.round();
    final y = (args['y'] as num?)?.round();
    await _checkApp('scroll', 'Scroll $direction', x: x, y: y);
    if (x != null && y != null) BixatKeyMouse.moveMouse(x: x, y: y);
    final (axis, sign) = switch (direction) {
      'up' => (ScrollAxis.vertical, -1),
      'left' => (ScrollAxis.horizontal, -1),
      'right' => (ScrollAxis.horizontal, 1),
      _ => (ScrollAxis.vertical, 1),
    };
    BixatKeyMouse.scrollMouse(distance: sign * amount, axis: axis);
    return ToolResult(
        {'success': true, 'message': 'Scrolled $direction by $amount'});
  }

  Future<ToolResult> _typeText(Map<String, dynamic> args) async {
    final text = _requireString(args, 'text');
    await _checkApp('type_text', 'Type ${_quote(text)}');
    BixatKeyMouse.enterText(text: text);
    return ToolResult(
        {'success': true, 'message': 'Typed ${text.length} characters'});
  }

  Future<ToolResult> _pressKeys(Map<String, dynamic> args) async {
    final raw = args['keys'];
    final names = raw is List ? raw : [raw];
    final keys = parseKeys(names);
    await _checkApp('press_keys', 'Press ${keys.map((k) => k.name).join(' + ')}');
    BixatKeyMouse.simulateKeyCombination(keys: keys);
    return ToolResult({
      'success': true,
      'message': 'Pressed ${keys.map((k) => k.name).join(' + ')}'
    });
  }

  Future<ToolResult> _wait(Map<String, dynamic> args) async {
    final seconds = ((args['seconds'] as num?)?.toDouble() ??
            (config?.defaultWaitSeconds ?? 1).toDouble())
        .clamp(0.0, 30.0);
    await Future.delayed(Duration(milliseconds: (seconds * 1000).round()));
    return ToolResult({'success': true, 'message': 'Waited ${seconds}s'});
  }

  Future<ToolResult> _screenInfo(Map<String, dynamic> args) async {
    final screen = await NativeBridge.getScreenInfo();
    final permissions = await NativeBridge.checkPermissions();
    String? app;
    if (permissions.accessibility) {
      try {
        app = (await NativeBridge.getUiTree(maxElements: 1)).app;
      } catch (_) {}
    }
    return ToolResult({
      'success': true,
      'message': 'Screen is ${screen.width}x${screen.height} points',
      'screen': screen.toJson(),
      'frontmost_app': app,
      'permissions': {
        'accessibility': permissions.accessibility,
        'screen_recording': permissions.screenRecording,
      },
      'control_paused': _paused,
    });
  }

  // ------------------------------------------------------------ definitions

  List<DesktopTool> _buildTools() => [
        DesktopTool(
          name: 'screenshot',
          acts: false,
          description:
              'Takes a screenshot of the main display. Use it to see the '
              'current state of the screen and to check that an action worked.',
          inputSchema: _schema({}),
          run: _screenshot,
        ),
        DesktopTool(
          name: 'get_ui_tree',
          acts: false,
          description:
              'Lists the buttons, fields, menus and other labelled elements of '
              'the frontmost app from the macOS accessibility tree, with exact '
              'centre coordinates. Faster and more precise than vision; try it '
              'before find_element for standard apps.',
          inputSchema: _schema({
            'filter': {
              'type': 'string',
              'description':
                  'Only elements whose label or role contains this text'
            },
            'max_elements': {
              'type': 'integer',
              'description': 'Maximum elements to return (default 200)'
            },
          }),
          run: _getUiTree,
        ),
        DesktopTool(
          name: 'find_element',
          acts: false,
          description:
              'Finds a UI element by description and returns its centre in '
              'screen points. Looks in the accessibility tree first, then uses '
              'a vision model on a fresh screenshot.',
          inputSchema: _schema({
            'description': {
              'type': 'string',
              'description':
                  'What to find, e.g. "the Save button" or "search field in '
                  'the toolbar"'
            },
          }, required: [
            'description'
          ]),
          run: _findElement,
        ),
        DesktopTool(
          name: 'click',
          description:
              'Clicks at x,y (screen points), or on an element found by '
              'description, or at the current mouse position if neither is '
              'given. Supports right click and double click.',
          inputSchema: _schema({
            'x': {'type': 'integer', 'description': 'X in screen points'},
            'y': {'type': 'integer', 'description': 'Y in screen points'},
            'element': {
              'type': 'string',
              'description': 'Element to find and click, used if x,y are absent'
            },
            'button': {
              'type': 'string',
              'enum': ['left', 'right', 'middle'],
              'description': 'Default left'
            },
            'clicks': {
              'type': 'integer',
              'description': '1 for a click, 2 for a double click'
            },
          }),
          run: _click,
        ),
        DesktopTool(
          name: 'move_mouse',
          description: 'Moves the mouse to x,y in screen points (for hovering).',
          inputSchema: _schema({
            'x': {'type': 'integer'},
            'y': {'type': 'integer'},
          }, required: [
            'x',
            'y'
          ]),
          run: _moveMouse,
        ),
        DesktopTool(
          name: 'drag',
          description:
              'Drags with the left button held from one point to another.',
          inputSchema: _schema({
            'from_x': {'type': 'integer'},
            'from_y': {'type': 'integer'},
            'to_x': {'type': 'integer'},
            'to_y': {'type': 'integer'},
          }, required: [
            'from_x',
            'from_y',
            'to_x',
            'to_y'
          ]),
          run: _drag,
        ),
        DesktopTool(
          name: 'scroll',
          description: 'Scrolls the mouse wheel, optionally over x,y first.',
          inputSchema: _schema({
            'direction': {
              'type': 'string',
              'enum': ['up', 'down', 'left', 'right']
            },
            'amount': {
              'type': 'integer',
              'description': 'Wheel steps, default 3'
            },
            'x': {'type': 'integer'},
            'y': {'type': 'integer'},
          }, required: [
            'direction'
          ]),
          run: _scroll,
        ),
        DesktopTool(
          name: 'type_text',
          description: 'Types text into the focused field.',
          inputSchema: _schema({
            'text': {'type': 'string'},
          }, required: [
            'text'
          ]),
          run: _typeText,
        ),
        DesktopTool(
          name: 'press_keys',
          description:
              'Presses a key or a shortcut, holding the keys together. '
              'Examples: ["cmd", "space"], ["cmd", "shift", "t"], ["enter"], '
              '["esc"], ["arrowDown"]. On macOS "delete" is Backspace and '
              '"forwardDelete" is Delete.',
          inputSchema: _schema({
            'keys': {
              'type': 'array',
              'items': {'type': 'string'},
              'description':
                  'Key names: leftCommand/cmd, leftShift/shift, leftAlt/alt/'
                  'option, leftControl/ctrl, returnKey/enter, escape/esc, tab, '
                  'space, delete, arrowUp/Down/Left/Right, a-z, 0-9, f1-f20'
            },
          }, required: [
            'keys'
          ]),
          run: _pressKeys,
        ),
        DesktopTool(
          name: 'wait',
          acts: false,
          description: 'Waits for an app or page to respond (0 to 30 seconds).',
          inputSchema: _schema({
            'seconds': {'type': 'number'},
          }, required: [
            'seconds'
          ]),
          run: _wait,
        ),
        DesktopTool(
          name: 'get_screen_info',
          acts: false,
          description:
              'Returns the screen size in points, the frontmost app, whether '
              'NextDesk has its permissions, and whether control is paused.',
          inputSchema: _schema({}),
          run: _screenInfo,
        ),
      ];

  static Map<String, dynamic> _schema(Map<String, dynamic> properties,
          {List<String> required = const []}) =>
      {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
      };

  static String _requireString(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value is String && value.isNotEmpty) return value;
    throw ArgumentError('Missing "$key"');
  }

  static num _requireNum(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value is num) return value;
    if (value is String && num.tryParse(value) != null) return num.parse(value);
    throw ArgumentError('Missing number "$key"');
  }

  /// Short form of [args] for logs.
  static String describeArgs(Map<String, dynamic> args) {
    final text = jsonEncode(args);
    return text.length > 120 ? '${text.substring(0, 117)}...' : text;
  }
}
