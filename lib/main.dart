import 'package:bixat_key_mouse/bixat_key_mouse.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'config/app_theme.dart';
import 'providers/app_state.dart';
import 'screens/main_screen.dart';
import 'services/config_service.dart';
import 'services/desktop_controller.dart';
import 'services/mcp_server.dart';
import 'services/native_bridge.dart';
import 'widgets/approval_dialog.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BixatKeyMouse.initialize();

  final configService = ConfigService();
  await configService.initialize();

  final controller = DesktopController(config: configService);
  NativeBridge.listenForStopHotkey(controller.pause);
  controller.onApprovalNeeded = (request) async {
    final context = _navigatorKey.currentContext;
    if (context == null) return ApprovalDecision.deny;
    return showApprovalDialog(context, request);
  };
  final mcpServer = McpServer(controller: controller);
  _keepMcpServerInSync(configService, mcpServer);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: configService),
        ChangeNotifierProvider.value(value: controller),
        ChangeNotifierProvider.value(value: mcpServer),
        ChangeNotifierProvider(
          create: (_) =>
              AppState(config: configService, controller: controller),
        ),
      ],
      child: const MyApp(),
    ),
  );
}

/// Starts, stops or restarts the MCP server whenever its settings change.
void _keepMcpServerInSync(ConfigService config, McpServer server) {
  (bool, int, String)? applied;
  Future<void> sync() async {
    final wanted = (config.mcpEnabled, config.mcpPort, config.mcpToken);
    if (wanted == applied) return;
    applied = wanted;
    if (config.mcpEnabled) {
      await server.start(port: config.mcpPort, token: config.mcpToken);
    } else {
      await server.stop();
    }
  }

  config.addListener(sync);
  sync();
}

final _navigatorKey = GlobalKey<NavigatorState>();

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NextDesk',
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: const MainScreen(),
    );
  }
}
