import 'dart:io';
import 'dart:convert';

/// What agents may do in an app.
enum AppPolicy {
  /// Act without asking.
  allow,

  /// Show the user each action first.
  ask,

  /// Refuse every action.
  block;

  String get label => switch (this) {
        AppPolicy.allow => 'Allow',
        AppPolicy.ask => 'Ask first',
        AppPolicy.block => 'Block',
      };
}

/// Per-app rules for actions (clicks, typing, keys). Apps are matched by name
/// or bundle id, ignoring case.
class AppRules {
  /// App name or bundle id -> policy.
  final Map<String, AppPolicy> rules;

  /// Policy for apps without a rule.
  final AppPolicy defaultPolicy;

  const AppRules({required this.rules, this.defaultPolicy = AppPolicy.allow});

  /// Apps where a stray action can send, publish, pay, run commands or change
  /// security settings as the user.
  static const sensitiveApps = <String>[
    'Messages',
    'Telegram',
    'WhatsApp',
    'Signal',
    'Slack',
    'Discord',
    'Microsoft Teams',
    'Mail',
    'Microsoft Outlook',
    'Spark',
    'Terminal',
    'iTerm2',
    'Warp',
    'System Settings',
    'Passwords',
    'Keychain Access',
    '1Password',
  ];

  /// The same kinds of app on Windows, by program name (the .exe without
  /// its extension), which is how NextDesk names Windows apps.
  static const sensitiveWindowsApps = <String>[
    'Telegram',
    'WhatsApp',
    'Signal',
    'slack',
    'Discord',
    'ms-teams',
    'Teams',
    'olk',
    'OUTLOOK',
    'thunderbird',
    'WindowsTerminal',
    'cmd',
    'powershell',
    'pwsh',
    'SystemSettings',
    'mmc',
    'regedit',
    '1Password',
    'KeePass',
    'KeePassXC',
    'Bitwarden',
  ];

  static AppRules get defaults => AppRules(rules: {
        for (final app
            in Platform.isWindows ? sensitiveWindowsApps : sensitiveApps)
          app: AppPolicy.ask,
      });

  AppPolicy policyFor({required String name, required String bundleId}) {
    final n = name.toLowerCase();
    final b = bundleId.toLowerCase();
    for (final entry in rules.entries) {
      final key = entry.key.toLowerCase();
      if (key.isNotEmpty && (key == n || key == b)) return entry.value;
    }
    return defaultPolicy;
  }

  /// The most restrictive of [policies]: block, then ask, then allow.
  static AppPolicy strictest(Iterable<AppPolicy> policies) =>
      policies.fold(AppPolicy.allow, (a, b) => a.index >= b.index ? a : b);

  AppRules withRule(String app, AppPolicy? policy) {
    final next = Map.of(rules)
      ..removeWhere((k, _) => k.toLowerCase() == app.toLowerCase());
    if (policy != null) next[app] = policy;
    return AppRules(rules: next, defaultPolicy: defaultPolicy);
  }

  AppRules withDefault(AppPolicy policy) =>
      AppRules(rules: rules, defaultPolicy: policy);

  String toJson() => jsonEncode({
        'default': defaultPolicy.name,
        'rules': {for (final e in rules.entries) e.key: e.value.name},
      });

  static AppRules fromJson(String? text) {
    if (text == null || text.isEmpty) return defaults;
    try {
      final map = jsonDecode(text) as Map<String, dynamic>;
      AppPolicy parse(Object? v) => AppPolicy.values
          .firstWhere((p) => p.name == v, orElse: () => AppPolicy.ask);
      return AppRules(
        defaultPolicy: parse(map['default']),
        rules: {
          for (final e in (map['rules'] as Map<String, dynamic>).entries)
            e.key: parse(e.value),
        },
      );
    } catch (_) {
      return defaults;
    }
  }
}
