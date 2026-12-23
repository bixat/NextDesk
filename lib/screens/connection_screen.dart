import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../config/app_theme.dart';
import '../services/app_rules.dart';
import '../services/config_service.dart';
import '../services/desktop_controller.dart';
import '../services/mcp_server.dart';
import '../services/native_bridge.dart';

/// Lets other AI agents (Claude Code, Claude Desktop, Cursor...) control this
/// Mac through NextDesk's MCP server, and shows what they do.
class ConnectionScreen extends StatefulWidget {
  const ConnectionScreen({super.key});

  @override
  State<ConnectionScreen> createState() => _ConnectionScreenState();
}

class _ConnectionScreenState extends State<ConnectionScreen> {
  PermissionStatus? _permissions;
  Timer? _permissionTimer;
  bool _showToken = false;
  late final TextEditingController _port;
  final TextEditingController _newApp = TextEditingController();
  final FocusNode _newAppFocus = FocusNode();
  List<InstalledApp> _installed = const [];
  bool _showNotInstalled = false;

  @override
  void initState() {
    super.initState();
    _port = TextEditingController(
        text: context.read<ConfigService>().mcpPort.toString());
    _refreshPermissions();
    NativeBridge.installedApps().then((apps) {
      if (mounted) setState(() => _installed = apps);
    });
    // Permissions are granted in System Settings; notice when that happens.
    _permissionTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _refreshPermissions());
  }

  @override
  void dispose() {
    _permissionTimer?.cancel();
    _port.dispose();
    _newApp.dispose();
    _newAppFocus.dispose();
    super.dispose();
  }

  Future<void> _refreshPermissions() async {
    try {
      final status = await NativeBridge.checkPermissions();
      if (mounted) setState(() => _permissions = status);
    } catch (_) {}
  }

  void _copy(String text, String what) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('$what copied'),
      backgroundColor: AppTheme.successGreen,
      duration: const Duration(seconds: 2),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final config = context.watch<ConfigService>();
    final server = context.watch<McpServer>();
    final controller = context.watch<DesktopController>();

    return Scaffold(
      backgroundColor: AppTheme.backgroundDark,
      appBar: AppBar(title: const Text('Agent connection')),
      body: LayoutBuilder(builder: (context, constraints) {
        final wide = constraints.maxWidth > 980;
        final left = [
          _stopCard(controller),
          const SizedBox(height: AppTheme.spaceMd),
          _sharingCard(config),
          const SizedBox(height: AppTheme.spaceMd),
          _serverCard(config, server),
          const SizedBox(height: AppTheme.spaceMd),
          // Windows needs no permissions for this.
          if (!Platform.isWindows) ...[
            _permissionsCard(),
            const SizedBox(height: AppTheme.spaceMd),
          ],
          _appRulesCard(config),
          const SizedBox(height: AppTheme.spaceMd),
          _setupCard(config, server),
        ];
        final log = _activityCard(controller);
        if (wide) {
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: ListView(
                  padding: const EdgeInsets.all(AppTheme.spaceLg),
                  children: left),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                    0, AppTheme.spaceLg, AppTheme.spaceLg, AppTheme.spaceLg),
                child: log,
              ),
            ),
          ]);
        }
        return ListView(
          padding: const EdgeInsets.all(AppTheme.spaceLg),
          children: [
            ...left,
            const SizedBox(height: AppTheme.spaceMd),
            SizedBox(height: 480, child: log),
          ],
        );
      }),
    );
  }

  // ------------------------------------------------------------------ cards

  Widget _card({required Widget child, Color? border}) => Container(
        padding: const EdgeInsets.all(AppTheme.spaceMd),
        decoration: BoxDecoration(
          color: AppTheme.surfaceDark,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(color: border ?? AppTheme.borderMedium),
        ),
        child: child,
      );

  Widget _title(String text, {String? subtitle, Widget? trailing}) => Row(
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(text,
                  style: const TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600)),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle,
                    style: const TextStyle(
                        color: AppTheme.textTertiary, fontSize: 13)),
              ],
            ]),
          ),
          if (trailing != null) trailing,
        ],
      );

  Widget _stopCard(DesktopController controller) {
    final paused = controller.isPaused;
    return _card(
      border: paused ? AppTheme.errorRed : AppTheme.borderMedium,
      child: Row(children: [
        Icon(paused ? Icons.block_rounded : Icons.mouse_rounded,
            color: paused ? AppTheme.errorRed : AppTheme.accentGreen),
        const SizedBox(width: AppTheme.spaceMd),
        Expanded(
          child: Text(
            paused
                ? 'Control is paused. Agents can still look at the screen but '
                    'cannot click or type.'
                : 'Agents can control the keyboard and mouse. '
                    'Press ${NativeBridge.stopHotkeyLabel} in any app '
                    'to stop them.',
            style: const TextStyle(color: AppTheme.textSecondary),
          ),
        ),
        const SizedBox(width: AppTheme.spaceMd),
        FilledButton.icon(
          onPressed: paused ? controller.resume : controller.pause,
          icon: Icon(paused ? Icons.play_arrow_rounded : Icons.stop_rounded),
          label: Text(paused ? 'Resume control' : 'Stop all control'),
          style: FilledButton.styleFrom(
            backgroundColor:
                paused ? AppTheme.primaryPurple : AppTheme.errorRed,
          ),
        ),
      ]),
    );
  }

  Widget _sharingCard(ConfigService config) {
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(
            child: Text('Working at the same time',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          Switch(
            value: config.waitForUser,
            onChanged: (v) => config.setWaitForUser(v),
          ),
        ]),
        const SizedBox(height: AppTheme.spaceXs),
        const Text(
          'Agents work in an app in the background when they can: they press '
          'buttons and type through the accessibility API, so your pointer '
          'stays yours. A blue ring shows where they act. When an action needs '
          'the real mouse or keyboard, the switch makes it wait until you stop '
          'using them for a moment.',
          style: TextStyle(color: AppTheme.textSecondary),
        ),
      ]),
    );
  }

  Widget _serverCard(ConfigService config, McpServer server) {
    final String status;
    final Color color;
    if (server.isRunning) {
      final clients = server.connectedClients;
      status = clients.isEmpty
          ? 'Listening on ${server.url}'
          : 'Listening on ${server.url} · used by ${clients.join(', ')}';
      color = AppTheme.accentGreen;
    } else if (server.lastError != null) {
      status = server.lastError!;
      color = AppTheme.errorRed;
    } else {
      status = 'Off';
      color = AppTheme.textTertiary;
    }

    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(
          'MCP server',
          subtitle: 'Lets AI agents on this Mac use NextDesk\'s tools. '
              'Only reachable from this computer, and only with the token.',
          trailing: Switch(
            value: config.mcpEnabled,
            onChanged: config.setMcpEnabled,
          ),
        ),
        const SizedBox(height: AppTheme.spaceMd),
        Row(children: [
          Icon(Icons.circle, size: 10, color: color),
          const SizedBox(width: AppTheme.spaceSm),
          Expanded(
            child: Text(status,
                style: TextStyle(color: color, fontSize: 13)),
          ),
          SizedBox(
            width: 90,
            child: TextField(
              controller: _port,
              keyboardType: TextInputType.number,
              style: const TextStyle(color: AppTheme.textPrimary),
              decoration:
                  const InputDecoration(labelText: 'Port', isDense: true),
              onSubmitted: (value) {
                final port = int.tryParse(value);
                if (port != null && port > 1023 && port < 65536) {
                  config.setMcpPort(port);
                } else {
                  _port.text = config.mcpPort.toString();
                }
              },
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _permissionsCard() {
    final p = _permissions;
    Widget row(String name, String why, bool? granted, VoidCallback onGrant) =>
        Padding(
          padding: const EdgeInsets.only(top: AppTheme.spaceSm),
          child: Row(children: [
            Icon(
              granted == true
                  ? Icons.check_circle_rounded
                  : Icons.error_outline_rounded,
              color: granted == true
                  ? AppTheme.accentGreen
                  : AppTheme.warningOrange,
              size: 20,
            ),
            const SizedBox(width: AppTheme.spaceSm),
            Expanded(
              child: Text.rich(TextSpan(children: [
                TextSpan(
                    text: '$name  ',
                    style: const TextStyle(color: AppTheme.textPrimary)),
                TextSpan(
                    text: why,
                    style: const TextStyle(
                        color: AppTheme.textTertiary, fontSize: 12)),
              ])),
            ),
            if (granted != true)
              TextButton(onPressed: onGrant, child: const Text('Grant')),
          ]),
        );

    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title('macOS permissions'),
        row('Accessibility', 'to click, type and read app controls',
            p?.accessibility, () async {
          await NativeBridge.requestAccessibility();
          await NativeBridge.openPrivacySettings('Privacy_Accessibility');
        }),
        row('Screen Recording', 'to take screenshots', p?.screenRecording,
            () async {
          await NativeBridge.requestScreenRecording();
          await NativeBridge.openPrivacySettings('Privacy_ScreenCapture');
        }),
        if (p != null && !p.screenRecording)
          const Padding(
            padding: EdgeInsets.only(top: AppTheme.spaceSm),
            child: Text(
              'After granting Screen Recording, quit and reopen NextDesk.',
              style: TextStyle(color: AppTheme.textTertiary, fontSize: 12),
            ),
          ),
      ]),
    );
  }

  Widget _policyMenu(AppPolicy value, ValueChanged<AppPolicy> onChanged) {
    Color color(AppPolicy p) => switch (p) {
          AppPolicy.allow => AppTheme.accentGreen,
          AppPolicy.ask => AppTheme.warningOrange,
          AppPolicy.block => AppTheme.errorRed,
        };
    return DropdownButton<AppPolicy>(
      value: value,
      isDense: true,
      underline: const SizedBox.shrink(),
      dropdownColor: AppTheme.surfaceMedium,
      items: [
        for (final p in AppPolicy.values)
          DropdownMenuItem(
            value: p,
            child: Text(p.label, style: TextStyle(color: color(p))),
          ),
      ],
      onChanged: (p) {
        if (p != null) onChanged(p);
      },
    );
  }

  Widget _appRulesCard(ConfigService config) {
    final rules = config.appRules;
    InstalledApp? installedFor(String key) {
      for (final app in _installed) {
        if (app.matches(key)) return app;
      }
      return null;
    }

    // Rules for installed apps come first; the default rules for apps that
    // are not installed stay in force (in case they are installed later)
    // but fold away.
    final names = rules.rules.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final known = _installed.isNotEmpty;
    final shown = [
      for (final n in names)
        if (!known || installedFor(n) != null) n
    ];
    final hidden = [
      for (final n in names)
        if (known && installedFor(n) == null) n
    ];

    void addRule(String key) {
      final name = key.trim();
      if (name.isEmpty) return;
      config.setAppRules(rules.withRule(name, AppPolicy.ask));
      _newApp.clear();
    }

    Widget ruleRow(String key) {
      final app = installedFor(key);
      final label = app?.displayName ?? key;
      return Row(children: [
        Expanded(
          child: Text.rich(TextSpan(children: [
            TextSpan(
                text: label,
                style: const TextStyle(color: AppTheme.textSecondary)),
            if (label.toLowerCase() != key.toLowerCase())
              TextSpan(
                  text: '  $key',
                  style: const TextStyle(
                      color: AppTheme.textTertiary, fontSize: 12)),
          ])),
        ),
        _policyMenu(rules.rules[key]!,
            (p) => config.setAppRules(rules.withRule(key, p))),
        IconButton(
          tooltip: 'Remove rule',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: () => config.setAppRules(rules.withRule(key, null)),
          icon: const Icon(Icons.close_rounded, color: AppTheme.textTertiary),
        ),
      ]);
    }

    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(
          'App permissions',
          subtitle: 'What agents may do in each app: clicks, typing and keys. '
              'Screenshots and reading are not affected. Apps that can send, '
              'pay or run commands start as "Ask first".',
        ),
        const SizedBox(height: AppTheme.spaceSm),
        Row(children: [
          const Expanded(
            child: Text('All other apps',
                style: TextStyle(
                    color: AppTheme.textPrimary, fontWeight: FontWeight.w600)),
          ),
          _policyMenu(rules.defaultPolicy,
              (p) => config.setAppRules(rules.withDefault(p))),
        ]),
        const Divider(color: AppTheme.borderSubtle),
        for (final name in shown) ruleRow(name),
        if (hidden.isNotEmpty) ...[
          TextButton.icon(
            onPressed: () =>
                setState(() => _showNotInstalled = !_showNotInstalled),
            icon: Icon(
                _showNotInstalled
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 18),
            label: Text(
                '${hidden.length} more for apps you don\'t have '
                '(kept in case you install them)',
                style: const TextStyle(fontSize: 12)),
          ),
          if (_showNotInstalled) for (final name in hidden) ruleRow(name),
        ],
        const SizedBox(height: AppTheme.spaceSm),
        Row(children: [
          Expanded(
            child: RawAutocomplete<InstalledApp>(
              textEditingController: _newApp,
              focusNode: _newAppFocus,
              displayStringForOption: (app) => app.displayName,
              optionsBuilder: (value) {
                final q = value.text.trim().toLowerCase();
                if (q.isEmpty) return const [];
                return _installed
                    .where((a) =>
                        !rules.rules.keys.any(a.matches) &&
                        (a.displayName.toLowerCase().contains(q) ||
                            a.name.toLowerCase().contains(q)))
                    .take(8);
              },
              onSelected: (app) => addRule(app.name),
              fieldViewBuilder: (context, controller, focus, onSubmit) =>
                  TextField(
                controller: controller,
                focusNode: focus,
                onSubmitted: (_) => addRule(controller.text),
                style: const TextStyle(color: AppTheme.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _installed.isEmpty
                      ? 'App name or bundle id, e.g. Safari'
                      : 'Add an app: start typing its name',
                ),
              ),
              optionsViewBuilder: (context, onSelected, options) => Align(
                alignment: Alignment.topLeft,
                child: Material(
                  color: AppTheme.surfaceLight,
                  elevation: 4,
                  borderRadius: BorderRadius.circular(8),
                  child: ConstrainedBox(
                    constraints:
                        const BoxConstraints(maxHeight: 280, maxWidth: 420),
                    child: ListView(
                      padding: EdgeInsets.zero,
                      shrinkWrap: true,
                      children: [
                        for (final app in options)
                          ListTile(
                            dense: true,
                            title: Text(app.displayName,
                                style: const TextStyle(
                                    color: AppTheme.textPrimary)),
                            subtitle: Text(
                                app.bundleId.isEmpty ? app.name : app.bundleId,
                                style: const TextStyle(
                                    color: AppTheme.textTertiary,
                                    fontSize: 11)),
                            onTap: () => onSelected(app),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppTheme.spaceSm),
          TextButton(
              onPressed: () => addRule(_newApp.text),
              child: const Text('Add')),
          TextButton(
            onPressed: () => config.setAppRules(
                AppRules.defaults.withDefault(rules.defaultPolicy)),
            child: const Text('Reset'),
          ),
        ]),
      ]),
    );
  }

  Widget _setupCard(ConfigService config, McpServer server) {
    final url = 'http://127.0.0.1:${config.mcpPort}/mcp';
    final token = config.mcpToken;
    final shownToken = _showToken ? token : '••••••••${token.substring(token.length - 4)}';
    final header = 'Authorization: Bearer $token';

    final claudeCode =
        'claude mcp add --transport http nextdesk $url --header "$header"';
    final cursor = const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'nextdesk': {
          'url': url,
          'headers': {'Authorization': 'Bearer $token'},
        }
      }
    });
    final claudeDesktop = const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'nextdesk': {
          'command': 'npx',
          'args': ['-y', 'mcp-remote', url, '--header', header],
        }
      }
    });

    Widget snippet(String title, String note, String text, String shown) =>
        Padding(
          padding: const EdgeInsets.only(top: AppTheme.spaceMd),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600)),
              ),
              TextButton.icon(
                onPressed: () => _copy(text, title),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copy'),
              ),
            ]),
            Text(note,
                style: const TextStyle(
                    color: AppTheme.textTertiary, fontSize: 12)),
            const SizedBox(height: AppTheme.spaceXs),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppTheme.spaceSm),
              decoration: BoxDecoration(
                color: AppTheme.backgroundDark,
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: SelectableText(shown,
                  style: const TextStyle(
                      fontFamily: 'Menlo',
                      fontSize: 12,
                      color: AppTheme.textSecondary)),
            ),
          ]),
        );

    String mask(String text) =>
        _showToken ? text : text.replaceAll(token, shownToken);

    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(
          'Connect an agent',
          subtitle: server.isRunning
              ? 'Add NextDesk once; then ask your agent to do things on screen.'
              : 'Turn the MCP server on first.',
        ),
        const SizedBox(height: AppTheme.spaceSm),
        Row(children: [
          const Text('Token  ', style: TextStyle(color: AppTheme.textSecondary)),
          Expanded(
            child: Text(shownToken,
                style: const TextStyle(
                    fontFamily: 'Menlo', color: AppTheme.textSecondary)),
          ),
          IconButton(
            tooltip: _showToken ? 'Hide' : 'Show',
            onPressed: () => setState(() => _showToken = !_showToken),
            icon: Icon(_showToken
                ? Icons.visibility_off_rounded
                : Icons.visibility_rounded),
          ),
          IconButton(
            tooltip: 'New token (disconnects agents using the old one)',
            onPressed: config.regenerateMcpToken,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ]),
        snippet('Claude Code', 'Run in a terminal.', claudeCode,
            mask(claudeCode)),
        snippet('Cursor and other HTTP clients', 'Add to the MCP config file.',
            cursor, mask(cursor)),
        snippet(
            'Claude Desktop',
            'Add to claude_desktop_config.json (needs Node.js for '
            'mcp-remote). On Windows it is in %APPDATA%\\Claude.',
            claudeDesktop,
            mask(claudeDesktop)),
      ]),
    );
  }

  Widget _activityCard(DesktopController controller) {
    final entries = controller.activity.reversed.toList();
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _title(
          'Activity',
          subtitle: 'Every action by NextDesk\'s agent and connected agents',
          trailing: entries.isEmpty
              ? null
              : TextButton(
                  onPressed: controller.clearActivity,
                  child: const Text('Clear')),
        ),
        const SizedBox(height: AppTheme.spaceSm),
        Expanded(
          child: entries.isEmpty
              ? const Center(
                  child: Text('No actions yet',
                      style: TextStyle(color: AppTheme.textTertiary)))
              : ListView.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, color: AppTheme.borderSubtle),
                  itemBuilder: (context, i) => _activityRow(entries[i]),
                ),
        ),
      ]),
    );
  }

  Widget _activityRow(ActivityEntry e) {
    final t = e.time;
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTheme.spaceSm),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(
          e.success ? Icons.check_rounded : Icons.close_rounded,
          size: 16,
          color: e.success ? AppTheme.accentGreen : AppTheme.errorRed,
        ),
        const SizedBox(width: AppTheme.spaceSm),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(TextSpan(children: [
              TextSpan(
                  text: e.tool,
                  style: const TextStyle(
                      color: AppTheme.textPrimary,
                      fontFamily: 'Menlo',
                      fontSize: 13)),
              TextSpan(
                  text: '  ${DesktopController.describeArgs(e.args)}',
                  style: const TextStyle(
                      color: AppTheme.textTertiary,
                      fontFamily: 'Menlo',
                      fontSize: 12)),
            ])),
            if (e.message.isNotEmpty)
              Text(e.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppTheme.textSecondary, fontSize: 12)),
          ]),
        ),
        const SizedBox(width: AppTheme.spaceSm),
        Text('$time · ${e.source}',
            style: const TextStyle(color: AppTheme.textTertiary, fontSize: 11)),
      ]),
    );
  }
}
