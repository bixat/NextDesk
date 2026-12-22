import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../services/desktop_controller.dart';

/// Asks the user whether an agent may perform [request]. Closing the dialog
/// any other way counts as a refusal.
Future<ApprovalDecision> showApprovalDialog(
    BuildContext context, ApprovalRequest request) async {
  final decision = await showDialog<ApprovalDecision>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _ApprovalDialog(request: request),
  );
  return decision ?? ApprovalDecision.deny;
}

class _ApprovalDialog extends StatelessWidget {
  final ApprovalRequest request;
  const _ApprovalDialog({required this.request});

  @override
  Widget build(BuildContext context) {
    final who = request.source == 'agent' ? 'NextDesk\'s agent' : request.source;
    return AlertDialog(
      backgroundColor: AppTheme.surfaceDark,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        side: const BorderSide(color: AppTheme.warningOrange),
      ),
      title: Row(children: [
        const Icon(Icons.front_hand_rounded, color: AppTheme.warningOrange),
        const SizedBox(width: AppTheme.spaceSm),
        Expanded(
          child: Text('Allow this in ${request.app.name}?',
              style: const TextStyle(color: AppTheme.textPrimary)),
        ),
      ]),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$who wants to:',
                style: const TextStyle(color: AppTheme.textSecondary)),
            const SizedBox(height: AppTheme.spaceSm),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppTheme.spaceMd),
              decoration: BoxDecoration(
                color: AppTheme.backgroundDark,
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: SelectableText(request.action,
                  style: const TextStyle(
                      color: AppTheme.textPrimary, fontSize: 15, height: 1.4)),
            ),
            const SizedBox(height: AppTheme.spaceMd),
            Text(
              '${request.app.name} is set to "Ask first" in Agent connection. '
              'No answer within 90 seconds counts as Deny.',
              style: const TextStyle(color: AppTheme.textTertiary, fontSize: 12),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ApprovalDecision.deny),
          style: TextButton.styleFrom(foregroundColor: AppTheme.errorRed),
          child: const Text('Deny'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, ApprovalDecision.forTenMinutes),
          child: Text('Allow ${request.app.name} for 10 min'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, ApprovalDecision.once),
          child: const Text('Allow once'),
        ),
      ],
    );
  }
}
