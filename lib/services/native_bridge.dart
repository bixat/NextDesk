import 'dart:io';

import 'package:flutter/services.dart';

/// Size of the primary display in points (the space mouse events use) and its
/// pixel density.
class ScreenInfo {
  final int width;
  final int height;
  final double scale;

  const ScreenInfo({
    required this.width,
    required this.height,
    required this.scale,
  });

  Map<String, dynamic> toJson() =>
      {'width': width, 'height': height, 'scale': scale};
}

class PermissionStatus {
  final bool accessibility;
  final bool screenRecording;

  const PermissionStatus({
    required this.accessibility,
    required this.screenRecording,
  });

  bool get allGranted => accessibility && screenRecording;
}

/// One element of the frontmost app's accessibility tree. [x] and [y] are the
/// element's centre in screen points, ready to pass to the mouse.
class UiElement {
  final int id;
  final String role;
  final String label;
  final int x;
  final int y;
  final int width;
  final int height;

  const UiElement({
    required this.id,
    required this.role,
    required this.label,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  factory UiElement.fromMap(Map<Object?, Object?> map) => UiElement(
        id: map['id'] as int,
        role: map['role'] as String? ?? '',
        label: map['label'] as String? ?? '',
        x: map['x'] as int,
        y: map['y'] as int,
        width: map['width'] as int,
        height: map['height'] as int,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role,
        'label': label,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
      };
}

class UiTree {
  final String app;
  final int pid;
  final String window;
  final List<UiElement> elements;
  final bool truncated;

  const UiTree({
    required this.app,
    this.pid = 0,
    required this.window,
    required this.elements,
    required this.truncated,
  });

  Map<String, dynamic> toJson() => {
        'app': app,
        'window': window,
        'truncated': truncated,
        'elements': elements.map((e) => e.toJson()).toList(),
      };
}

/// A running application.
class AppInfo {
  final String name;
  final String bundleId;
  final int pid;
  final bool frontmost;

  const AppInfo(
      {required this.name,
      required this.bundleId,
      required this.pid,
      this.frontmost = false});

  factory AppInfo.fromMap(Map<Object?, Object?>? map) => AppInfo(
        name: map?['name'] as String? ?? '',
        bundleId: map?['bundleId'] as String? ?? '',
        pid: map?['pid'] as int? ?? 0,
        frontmost: map?['frontmost'] as bool? ?? false,
      );

  bool get isKnown => pid != 0;
}

/// An installed app, for picking one in the app rules list. [name] and
/// [bundleId] are what rules match; [displayName] is for showing.
class InstalledApp {
  final String name;
  final String bundleId;
  final String displayName;

  const InstalledApp(
      {required this.name, required this.bundleId, required this.displayName});

  factory InstalledApp.fromMap(Map<Object?, Object?> map) => InstalledApp(
        name: map['name'] as String? ?? '',
        bundleId: map['bundleId'] as String? ?? '',
        displayName: map['displayName'] as String? ?? '',
      );

  /// Whether a rule for [key] applies to this app.
  bool matches(String key) {
    final k = key.toLowerCase();
    return k.isNotEmpty &&
        (k == name.toLowerCase() || k == bundleId.toLowerCase());
  }
}

/// Calls into the native code: `macos/Runner/MainFlutterWindow.swift` on
/// macOS, `windows/runner/native_bridge.cpp` on Windows.
class NativeBridge {
  static const _channel = MethodChannel('nextdesk/native');

  /// Calls [onStop] when the user presses the stop shortcut
  /// ([stopHotkeyLabel]).
  static void listenForStopHotkey(void Function() onStop) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stopHotkey') onStop();
    });
  }

  /// The stop shortcut as shown to the user.
  static String get stopHotkeyLabel => Platform.isWindows
      ? 'Ctrl+Alt+Shift+. (period)'
      : '⌃⌥⌘. (Control-Option-Command-Period)';

  /// Windows only: the primary display as top-down BGRA pixels.
  static Future<({int width, int height, Uint8List bytes})?>
      captureScreen() async {
    final map =
        await _channel.invokeMapMethod<String, Object?>('captureScreen');
    if (map == null) return null;
    return (
      width: map['width'] as int,
      height: map['height'] as int,
      bytes: map['bytes'] as Uint8List,
    );
  }

  static Future<ScreenInfo> getScreenInfo() async {
    final map = await _channel.invokeMapMethod<String, Object?>('getScreenInfo');
    return ScreenInfo(
      width: map?['width'] as int? ?? 0,
      height: map?['height'] as int? ?? 0,
      scale: (map?['scale'] as num?)?.toDouble() ?? 1.0,
    );
  }

  static Future<PermissionStatus> checkPermissions() async {
    final map =
        await _channel.invokeMapMethod<String, Object?>('checkPermissions');
    return PermissionStatus(
      accessibility: map?['accessibility'] as bool? ?? false,
      screenRecording: map?['screenRecording'] as bool? ?? false,
    );
  }

  /// Apps that keystrokes may reach now: the frontmost app and the app with
  /// keyboard focus, which usually are the same.
  static Future<List<AppInfo>> keyboardTargets() async {
    final list =
        await _channel.invokeListMethod<Object?>('keyboardTargets') ?? const [];
    return [
      for (final item in list) AppInfo.fromMap(item as Map<Object?, Object?>?)
    ];
  }

  /// Hides NextDesk so the previous app gets focus back.
  static Future<void> hideSelf() => _channel.invokeMethod('hideSelf');

  /// The app whose window is under the screen point [x],[y].
  static Future<AppInfo> appAtPoint(int x, int y) async => AppInfo.fromMap(
      await _channel
          .invokeMapMethod<Object?, Object?>('appAtPoint', {'x': x, 'y': y}));

  static Future<void> activateApp(int pid) =>
      _channel.invokeMethod('activateApp', {'pid': pid});

  /// Brings NextDesk to the front, e.g. to ask the user something.
  static Future<void> activateSelf() => _channel.invokeMethod('activateSelf');

  static Future<void> requestAccessibility() =>
      _channel.invokeMethod('requestAccessibility');

  static Future<void> requestScreenRecording() =>
      _channel.invokeMethod('requestScreenRecording');

  static Future<void> openPrivacySettings(String pane) =>
      _channel.invokeMethod('openPrivacySettings', {'pane': pane});

  /// Reads the accessibility tree of the frontmost app, or of the app with
  /// [pid] even while it is behind other windows. Throws a
  /// [PlatformException] with code `no_accessibility` without the permission.
  static Future<UiTree> getUiTree({int maxElements = 300, int? pid}) async {
    final map = await _channel.invokeMapMethod<String, Object?>(
      'getUiTree',
      {'maxElements': maxElements, if (pid != null) 'pid': pid},
    );
    final elements = (map?['elements'] as List? ?? [])
        .map((e) => UiElement.fromMap(e as Map<Object?, Object?>))
        .toList();
    return UiTree(
      app: map?['app'] as String? ?? '',
      pid: map?['pid'] as int? ?? 0,
      window: map?['window'] as String? ?? '',
      elements: elements,
      truncated: map?['truncated'] as bool? ?? false,
    );
  }

  /// Installed apps (macOS app folders, the Windows Start menu), sorted by
  /// name. Empty if they can't be read.
  static Future<List<InstalledApp>> installedApps() async {
    try {
      final list =
          await _channel.invokeListMethod<Object?>('installedApps') ?? const [];
      final apps = [
        for (final item in list)
          InstalledApp.fromMap(item as Map<Object?, Object?>)
      ]..removeWhere((a) => a.name.isEmpty);
      apps.sort((a, b) =>
          a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
      return apps;
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  // ---------------------------------------------------- background actions

  /// A running app by name or bundle id, or null.
  static Future<AppInfo?> findApp(String name) async {
    final map = await _channel
        .invokeMapMethod<Object?, Object?>('findApp', {'name': name});
    return map == null ? null : AppInfo.fromMap(map);
  }

  /// Presses element [id] of the last tree read for [pid] through the
  /// accessibility API, or opens its context menu when [menu] is set. The
  /// pointer does not move and the app does not come forward.
  static Future<void> pressElement(int pid, int id, {bool menu = false}) =>
      _channel.invokeMethod(
          'pressElement', {'pid': pid, 'id': id, 'menu': menu});

  /// Inserts [text] at the caret of element [id], or of [pid]'s focused
  /// element, without keystrokes. Returns "inserted" or "appended".
  static Future<String?> insertText(int pid, String text, {int? id}) =>
      _channel.invokeMethod<String>(
          'insertText', {'pid': pid, 'text': text, if (id != null) 'id': id});

  /// Sends key presses to [pid] only, with modifier [flags] held; to
  /// element [id] of its last tree read when given.
  static Future<void> postKeys(int pid, List<int> keyCodes, int flags,
          {int? id}) =>
      _channel.invokeMethod('postKeys', {
        'pid': pid,
        'keyCodes': keyCodes,
        'flags': flags,
        if (id != null) 'id': id,
      });

  /// Seconds since the user last used a real mouse, trackpad or keyboard.
  static Future<double> hidIdleSeconds() async =>
      (await _channel.invokeMethod<num>('hidIdleSeconds'))?.toDouble() ?? 0;

  /// Briefly marks the screen point where an agent acted.
  static Future<void> showAgentCursor(int x, int y) =>
      _channel.invokeMethod('showAgentCursor', {'x': x, 'y': y});
}
