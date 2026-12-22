/// Result of looking for a UI element on screen.
///
/// [x] and [y] are screen points (the mouse's coordinate space), not pixels of
/// the screenshot.
class DetectionResult {
  /// `success`, `not_found` or `error`.
  final String status;
  final int? x;
  final int? y;
  final String? screenshotDescription;
  final String? errorMessage;

  /// The model that answered, or `accessibility` for the UI tree.
  final String? model;

  const DetectionResult({
    required this.status,
    this.x,
    this.y,
    this.screenshotDescription,
    this.errorMessage,
    this.model,
  });

  const DetectionResult.error(String message)
      : this(status: 'error', errorMessage: message);

  bool get isSuccess => status == 'success';

  Map<String, dynamic> toJson() => {
        'status': status,
        'x': x,
        'y': y,
        'screenshot_description': screenshotDescription,
        'error_message': errorMessage,
        'model': model,
      };
}
