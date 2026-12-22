import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../config/app_theme.dart';
import '../providers/app_state.dart';
import '../services/config_service.dart';
import '../services/grounding.dart';

/// Choose the reasoning model and the model that locates UI elements.
/// Changes apply as soon as they are made.
class ModelSettingsCard extends StatefulWidget {
  const ModelSettingsCard({super.key});

  @override
  State<ModelSettingsCard> createState() => _ModelSettingsCardState();
}

class _ModelSettingsCardState extends State<ModelSettingsCard> {
  static const _custom = '__custom__';
  late final TextEditingController _agentModel;
  late final TextEditingController _customGrounding;
  late String _groundingChoice;
  late CoordinateFormat _customFormat;

  @override
  void initState() {
    super.initState();
    final config = context.read<ConfigService>();
    _agentModel = TextEditingController(text: config.agentModel);
    final isPreset =
        GroundingModel.presets.any((p) => p.id == config.groundingModelId);
    _groundingChoice = isPreset ? config.groundingModelId : _custom;
    _customGrounding =
        TextEditingController(text: isPreset ? '' : config.groundingModelId);
    _customFormat = config.groundingModel.format;
  }

  @override
  void dispose() {
    _agentModel.dispose();
    _customGrounding.dispose();
    super.dispose();
  }

  Future<void> _saveAgentModel() async {
    final config = context.read<ConfigService>();
    final appState = context.read<AppState>();
    if (_agentModel.text.trim() == config.agentModel) return;
    await config.setAgentModel(_agentModel.text);
    await appState.reinitializeServices();
    _agentModel.text = config.agentModel;
    _saved('Agent model set to ${config.agentModel}');
  }

  Future<void> _saveGrounding() async {
    final config = context.read<ConfigService>();
    if (_groundingChoice == _custom) {
      if (_customGrounding.text.trim().isEmpty) return;
      await config.setGroundingModel(_customGrounding.text, _customFormat);
    } else {
      final preset =
          GroundingModel.presets.firstWhere((p) => p.id == _groundingChoice);
      await config.setGroundingModel(preset.id, preset.format);
    }
    _saved('Vision model set to ${config.groundingModelId}');
  }

  void _saved(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: AppTheme.successGreen,
      duration: const Duration(seconds: 2),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final labelStyle = Theme.of(context).textTheme.titleSmall?.copyWith(
        color: AppTheme.textPrimary, fontWeight: FontWeight.w600);
    final hintStyle = Theme.of(context)
        .textTheme
        .bodySmall
        ?.copyWith(color: AppTheme.textTertiary);

    return Container(
      padding: const EdgeInsets.all(AppTheme.spaceMd),
      decoration: BoxDecoration(
        color: AppTheme.surfaceDark,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.borderMedium),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Agent model', style: labelStyle),
          const SizedBox(height: AppTheme.spaceXs),
          Text(
              'Plans the steps and calls the tools. Any OpenRouter model id '
              'with tool calling and image input.',
              style: hintStyle),
          const SizedBox(height: AppTheme.spaceSm),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _agentModel,
                onSubmitted: (_) => _saveAgentModel(),
                style: const TextStyle(color: AppTheme.textPrimary),
                decoration: const InputDecoration(
                  hintText: ConfigService.defaultAgentModel,
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: AppTheme.spaceSm),
            TextButton(onPressed: _saveAgentModel, child: const Text('Apply')),
          ]),
          const SizedBox(height: AppTheme.spaceLg),
          Text('Vision model', style: labelStyle),
          const SizedBox(height: AppTheme.spaceXs),
          Text(
              'Finds elements on screen when the accessibility tree cannot. '
              'Models trained for UI grounding are far more accurate than '
              'general chat models.',
              style: hintStyle),
          const SizedBox(height: AppTheme.spaceSm),
          DropdownButtonFormField<String>(
            initialValue: _groundingChoice,
            isExpanded: true,
            dropdownColor: AppTheme.surfaceMedium,
            style: const TextStyle(color: AppTheme.textPrimary),
            decoration: const InputDecoration(isDense: true),
            items: [
              for (final preset in GroundingModel.presets)
                DropdownMenuItem(
                  value: preset.id,
                  child: Text('${preset.label}  ·  ${preset.id}',
                      overflow: TextOverflow.ellipsis),
                ),
              const DropdownMenuItem(
                  value: _custom, child: Text('Custom model id…')),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() => _groundingChoice = value);
              if (value != _custom) _saveGrounding();
            },
          ),
          if (_groundingChoice == _custom) ...[
            const SizedBox(height: AppTheme.spaceSm),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _customGrounding,
                  onSubmitted: (_) => _saveGrounding(),
                  style: const TextStyle(color: AppTheme.textPrimary),
                  decoration: const InputDecoration(
                    hintText: 'provider/model-id',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: AppTheme.spaceSm),
              DropdownButton<CoordinateFormat>(
                value: _customFormat,
                dropdownColor: AppTheme.surfaceMedium,
                style: const TextStyle(color: AppTheme.textPrimary),
                items: const [
                  DropdownMenuItem(
                      value: CoordinateFormat.normalized1000,
                      child: Text('0–1000 coordinates')),
                  DropdownMenuItem(
                      value: CoordinateFormat.pixels,
                      child: Text('Pixel coordinates')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _customFormat = value);
                },
              ),
              const SizedBox(width: AppTheme.spaceSm),
              TextButton(
                  onPressed: _saveGrounding, child: const Text('Apply')),
            ]),
          ],
        ],
      ),
    );
  }
}
