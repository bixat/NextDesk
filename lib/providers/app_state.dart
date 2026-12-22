import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:isar/isar.dart' hide Schema;
import 'package:path_provider/path_provider.dart';
import '../models/react_agent_state.dart';
import '../models/task.dart';
import '../services/automation_service.dart';
import '../services/config_service.dart';
import '../services/desktop_controller.dart';
import '../services/native_bridge.dart';
import '../services/openrouter_service.dart';

/// Runs NextDesk's own agent and keeps the task history.
class AppState extends ChangeNotifier {
  OpenRouterService? _model;
  late Isar _isar;
  late AutomationService _automationService;
  final ReActAgentState _agentState = ReActAgentState();
  final ConfigService? config;
  final DesktopController controller;

  List<Task> tasks = [];
  Task? currentTask;
  String? currentStep;
  bool isExecuting = false;
  bool isPaused = false;
  bool shouldStop = false;
  Uint8List? lastScreenshot;
  String status = 'Ready';
  List<Map<String, dynamic>> executionLog = [];
  List<String> thoughtLog = [];

  Future<String> Function(String question)? _userPromptCallback;

  AppState({this.config, required this.controller}) {
    _automationService = _buildAutomationService();
    controller.addListener(_onControllerChanged);
    _initializeServices();
  }

  AutomationService _buildAutomationService() => AutomationService(
        controller: controller,
        config: config,
        onUserPrompt: _userPromptCallback,
        onStatusUpdate: (msg) {
          status = msg;
          notifyListeners();
        },
      );

  void _onControllerChanged() {
    // The stop button or hotkey also ends NextDesk's own task.
    if (controller.isPaused && isExecuting && !shouldStop) stopExecution();
    final frame = controller.lastFrame?.jpeg;
    if (frame != null && !identical(frame, lastScreenshot)) {
      lastScreenshot = frame;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void setUserPromptCallback(
      Future<String> Function(String question) callback) {
    _userPromptCallback = callback;
    _automationService = _buildAutomationService();
  }

  Future<void> _initializeServices() async {
    final dir = await getApplicationDocumentsDirectory();
    _isar = await Isar.open([TaskSchema], directory: dir.path);
    await loadTasks();
    _model = OpenRouterService.initialize(config);
  }

  /// Reinitialize services (e.g., after API key or model changes)
  Future<void> reinitializeServices() async {
    _model = OpenRouterService.initialize(config);
    status = _model != null
        ? 'Connected - Ready to process tasks'
        : 'API key required - Please configure in Settings';
    notifyListeners();
  }

  Future<void> loadTasks() async {
    tasks = await _isar.tasks.where().sortByCreatedAtDesc().findAll();
    notifyListeners();
  }

  Future<void> processUserInput(String input) async {
    if (config == null || !config!.isOpenRouterConfigured || _model == null) {
      status =
          '⚠️ OpenRouter API key not configured. Please add your API key in Settings.';
      notifyListeners();
      return;
    }
    if (controller.isPaused) {
      status = 'Desktop control is paused. Resume it in Agent connection.';
      notifyListeners();
      return;
    }

    isExecuting = true;
    isPaused = false;
    shouldStop = false;
    status = 'Starting...';
    _agentState.reset();
    thoughtLog = [];
    executionLog = [];
    notifyListeners();

    // Step out of the way: hand focus back to the app the user was in, so
    // the agent's keys and clicks go there and not into NextDesk.
    try {
      await NativeBridge.hideSelf();
      await Future.delayed(const Duration(milliseconds: 400));
    } catch (_) {}

    final task = Task()..prompt = input;
    await _isar.writeTxn(() => _isar.tasks.put(task));
    currentTask = task;
    await loadTasks();

    var outcome = TaskStatus.failed;
    try {
      final chat = _model!.startChat(
        systemPrompt: OpenRouterService.getReActSystemPrompt(),
        tools: _automationService.toolDefinitions,
      );
      var response = await chat.sendMessage('Task: $input');
      final maxIterations = config?.maxIterations ?? 20;
      var nudges = 0;

      for (_agentState.iterationCount = 1;
          _agentState.iterationCount <= maxIterations;
          _agentState.iterationCount++) {
        if (await _waitWhilePaused()) {
          status = 'Stopped by user';
          break;
        }

        final text = response.text ?? '';
        _recordThought(text, response.functionCalls);

        if (response.functionCalls.isEmpty) {
          final upper = text.toUpperCase();
          if (upper.contains('TASK COMPLETE')) {
            outcome = TaskStatus.completed;
            status = 'Task completed in ${_agentState.iterationCount} steps';
            break;
          }
          if (upper.contains('TASK FAILED')) {
            status = 'Agent gave up: ${_summary(text)}';
            break;
          }
          if (++nudges > 2) {
            status = 'Agent stopped responding with actions';
            break;
          }
          response = await chat.sendMessage(
              'Continue: call the next tool, or reply "TASK COMPLETE" if '
              'the task is done.');
          continue;
        }
        nudges = 0;

        final results = <(OpenRouterFunctionCall, ToolResult)>[];
        for (final call in response.functionCalls) {
          if (shouldStop) break;
          currentStep = '${call.name}(${jsonEncode(call.args)})';
          notifyListeners();

          final result = await _automationService.execute(call.name, call.args);
          _agentState.lastObservation = jsonEncode(result.data);
          executionLog.add({
            'function': call.name,
            'args': call.args,
            'response': result.data,
            'timestamp': DateTime.now().toIso8601String(),
            'thought': _agentState.currentThought,
          });
          results.add((call, result));
        }
        if (shouldStop) {
          status = 'Stopped by user';
          break;
        }
        response = await chat.sendToolResults(results);
      }

      if (_agentState.iterationCount > maxIterations) {
        status = 'Stopped after $maxIterations steps without finishing. '
            'Raise the limit in Settings if the task needs more.';
      }
    } catch (e) {
      status = 'Error: $e';
      debugPrint('Agent error: $e');
    } finally {
      task
        ..status = outcome
        ..thoughts = List.of(thoughtLog)
        ..steps = executionLog.map(jsonEncode).toList();
      await _isar.writeTxn(() => _isar.tasks.put(task));
      isExecuting = false;
      isPaused = false;
      currentStep = null;
      _agentState.isReasoning = false;
      await loadTasks();
      notifyListeners();
    }
  }

  /// Waits while the agent is paused. Returns true if it was stopped.
  Future<bool> _waitWhilePaused() async {
    while (isPaused && !shouldStop) {
      await Future.delayed(const Duration(milliseconds: 300));
    }
    return shouldStop;
  }

  void _recordThought(String text, List<OpenRouterFunctionCall> calls) {
    final match = RegExp(r'THOUGHT:\s*(.+)', caseSensitive: false)
        .firstMatch(text);
    var thought = match?.group(1)?.trim() ?? _summary(text);
    if (thought.isEmpty && calls.isNotEmpty) {
      thought = 'Calling ${calls.map((c) => c.name).join(', ')}';
    }
    _agentState.currentThought = thought;
    _agentState.isReasoning = thought.isNotEmpty;
    if (thought.isNotEmpty) thoughtLog.add(thought);
    notifyListeners();
  }

  static String _summary(String text) {
    final trimmed = text.trim();
    return trimmed.length > 240 ? '${trimmed.substring(0, 240)}…' : trimmed;
  }

  Future<void> deleteTask(int taskId) async {
    await _isar.writeTxn(() => _isar.tasks.delete(taskId));
    await loadTasks();
  }

  Future<void> rerunTask(Task task) => processUserInput(task.prompt);

  void pauseExecution() {
    if (isExecuting && !isPaused) {
      isPaused = true;
      status = 'Execution paused';
      notifyListeners();
    }
  }

  void resumeExecution() {
    if (isExecuting && isPaused) {
      isPaused = false;
      status = 'Execution resumed';
      notifyListeners();
    }
  }

  void stopExecution() {
    if (isExecuting) {
      shouldStop = true;
      isPaused = false;
      status = 'Stopping...';
      notifyListeners();
    }
  }

  ReActAgentState get agentState => _agentState;
  List<String> get thoughts => thoughtLog;
  OpenRouterService? get model => _model;
}
