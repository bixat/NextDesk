import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_rules.dart';
import 'grounding.dart';

/// Service for managing application configuration
/// Supports environment variables as defaults and user-provided custom values
class ConfigService extends ChangeNotifier {
  static const String _keyUseEnvOpenRouter = 'use_env_openrouter';
  static const String _keyCustomOpenRouterKey = 'custom_openrouter_key';
  static const String _keyMaxIterations = 'max_iterations';
  static const String _keyScreenshotQuality = 'screenshot_quality';
  static const String _keyDefaultWaitSeconds = 'default_wait_seconds';
  static const String _keyAgentModel = 'agent_model';
  static const String _keyGroundingModel = 'grounding_model';
  static const String _keyGroundingFormat = 'grounding_format';
  static const String _keyMcpEnabled = 'mcp_enabled';
  static const String _keyWaitForUser = 'wait_for_user_idle';
  static const String _keyMcpPort = 'mcp_port';
  static const String _keyMcpToken = 'mcp_token';
  static const String _keyAppRules = 'app_rules';

  static const String defaultAgentModel = 'google/gemini-3-flash-preview';
  static const int defaultMcpPort = 7457;

  SharedPreferences? _prefs;
  bool _isInitialized = false;

  // Default values from environment variables
  String? _envOpenRouterKey;

  // User preferences
  bool _useEnvOpenRouter = true;
  String _customOpenRouterKey = '';
  int _maxIterations = 20;
  double _screenshotQuality = 0.8;
  int _defaultWaitSeconds = 2;
  String _agentModel = defaultAgentModel;
  String _groundingModel = GroundingModel.defaultModel.id;
  CoordinateFormat _groundingFormat = GroundingModel.defaultModel.format;
  bool _mcpEnabled = false;
  bool _waitForUser = true;
  int _mcpPort = defaultMcpPort;
  String _mcpToken = '';
  AppRules _appRules = AppRules.defaults;

  ConfigService() {
    _loadEnvVariables();
  }

  /// Load environment variables
  void _loadEnvVariables() {
    _envOpenRouterKey = Platform.environment['OPENROUTER_API_KEY'];
  }

  /// Initialize the service and load saved preferences
  Future<void> initialize() async {
    if (_isInitialized) return;

    _prefs = await SharedPreferences.getInstance();
    await _loadPreferences();
    _isInitialized = true;
    notifyListeners();
  }

  /// Load preferences from storage
  Future<void> _loadPreferences() async {
    if (_prefs == null) return;

    _useEnvOpenRouter = _prefs!.getBool(_keyUseEnvOpenRouter) ?? true;
    _customOpenRouterKey = _prefs!.getString(_keyCustomOpenRouterKey) ?? '';
    _maxIterations = _prefs!.getInt(_keyMaxIterations) ?? 20;
    _screenshotQuality = _prefs!.getDouble(_keyScreenshotQuality) ?? 0.8;
    _defaultWaitSeconds = _prefs!.getInt(_keyDefaultWaitSeconds) ?? 2;
    _agentModel = _prefs!.getString(_keyAgentModel) ?? defaultAgentModel;
    _groundingModel =
        _prefs!.getString(_keyGroundingModel) ?? GroundingModel.defaultModel.id;
    _groundingFormat = CoordinateFormat.values.firstWhere(
      (f) => f.name == _prefs!.getString(_keyGroundingFormat),
      orElse: () => GroundingModel.defaultModel.format,
    );
    _mcpEnabled = _prefs!.getBool(_keyMcpEnabled) ?? false;
    _waitForUser = _prefs!.getBool(_keyWaitForUser) ?? true;
    _mcpPort = _prefs!.getInt(_keyMcpPort) ?? defaultMcpPort;
    _mcpToken = _prefs!.getString(_keyMcpToken) ?? '';
    _appRules = AppRules.fromJson(_prefs!.getString(_keyAppRules));
    if (_mcpToken.isEmpty) await regenerateMcpToken();
  }

  // Getters
  bool get isInitialized => _isInitialized;

  bool get hasEnvOpenRouterKey =>
      _envOpenRouterKey != null && _envOpenRouterKey!.isNotEmpty;

  String? get envOpenRouterKey => _envOpenRouterKey;

  bool get useEnvOpenRouter => _useEnvOpenRouter;
  String get customOpenRouterKey => _customOpenRouterKey;
  int get maxIterations => _maxIterations;
  double get screenshotQuality => _screenshotQuality;
  int get defaultWaitSeconds => _defaultWaitSeconds;
  String get agentModel => _agentModel;
  String get groundingModelId => _groundingModel;
  bool get mcpEnabled => _mcpEnabled;

  /// Actions that take the real mouse and keyboard wait until the user has
  /// stopped using them for a moment. Background actions never wait.
  bool get waitForUser => _waitForUser;
  int get mcpPort => _mcpPort;
  String get mcpToken => _mcpToken;
  AppRules get appRules => _appRules;

  Future<void> setAppRules(AppRules rules) async {
    _appRules = rules;
    await _prefs?.setString(_keyAppRules, rules.toJson());
    notifyListeners();
  }

  /// The grounding model, with its coordinate format. A custom model id uses
  /// the format chosen in Settings.
  GroundingModel get groundingModel =>
      GroundingModel.resolve(_groundingModel, _groundingFormat);

  /// Get the active OpenRouter API key (env or custom)
  String get openRouterApiKey {
    if (_useEnvOpenRouter && hasEnvOpenRouterKey) {
      return _envOpenRouterKey!;
    }
    return _customOpenRouterKey;
  }

  /// Check if OpenRouter is properly configured
  bool get isOpenRouterConfigured => openRouterApiKey.isNotEmpty;

  // Setters with persistence

  Future<void> setUseEnvOpenRouter(bool value) async {
    _useEnvOpenRouter = value;
    await _prefs?.setBool(_keyUseEnvOpenRouter, value);
    notifyListeners();
  }

  Future<void> setCustomOpenRouterKey(String value) async {
    _customOpenRouterKey = value;
    await _prefs?.setString(_keyCustomOpenRouterKey, value);
    notifyListeners();
  }

  Future<void> setMaxIterations(int value) async {
    _maxIterations = value;
    await _prefs?.setInt(_keyMaxIterations, value);
    notifyListeners();
  }

  Future<void> setScreenshotQuality(double value) async {
    _screenshotQuality = value;
    await _prefs?.setDouble(_keyScreenshotQuality, value);
    notifyListeners();
  }

  Future<void> setDefaultWaitSeconds(int value) async {
    _defaultWaitSeconds = value;
    await _prefs?.setInt(_keyDefaultWaitSeconds, value);
    notifyListeners();
  }

  Future<void> setAgentModel(String value) async {
    _agentModel = value.trim().isEmpty ? defaultAgentModel : value.trim();
    await _prefs?.setString(_keyAgentModel, _agentModel);
    notifyListeners();
  }

  Future<void> setGroundingModel(String id, CoordinateFormat format) async {
    _groundingModel =
        id.trim().isEmpty ? GroundingModel.defaultModel.id : id.trim();
    _groundingFormat = format;
    await _prefs?.setString(_keyGroundingModel, _groundingModel);
    await _prefs?.setString(_keyGroundingFormat, format.name);
    notifyListeners();
  }

  Future<void> setMcpEnabled(bool value) async {
    _mcpEnabled = value;
    await _prefs?.setBool(_keyMcpEnabled, value);
    notifyListeners();
  }

  Future<void> setWaitForUser(bool value) async {
    _waitForUser = value;
    await _prefs?.setBool(_keyWaitForUser, value);
    notifyListeners();
  }

  Future<void> setMcpPort(int value) async {
    _mcpPort = value;
    await _prefs?.setInt(_keyMcpPort, value);
    notifyListeners();
  }

  /// Creates a new token; agents using the old one lose access.
  Future<void> regenerateMcpToken() async {
    final random = Random.secure();
    _mcpToken = List.generate(32, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    await _prefs?.setString(_keyMcpToken, _mcpToken);
    notifyListeners();
  }

  /// Reset all settings to defaults
  Future<void> resetToDefaults() async {
    _useEnvOpenRouter = true;
    _customOpenRouterKey = '';
    _maxIterations = 20;
    _screenshotQuality = 0.8;
    _defaultWaitSeconds = 2;
    _agentModel = defaultAgentModel;
    _groundingModel = GroundingModel.defaultModel.id;
    _groundingFormat = GroundingModel.defaultModel.format;
    _mcpEnabled = false;
    _waitForUser = true;
    _mcpPort = defaultMcpPort;
    _appRules = AppRules.defaults;

    // Keep the MCP token so connected agents are not cut off by a reset.
    final token = _mcpToken;
    await _prefs?.clear();
    _mcpToken = token;
    await _prefs?.setString(_keyMcpToken, token);
    notifyListeners();
  }
}
