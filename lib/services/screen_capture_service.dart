import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'grounding.dart';
import 'native_bridge.dart';

/// A screenshot of the primary display, resized for vision models, with the
/// geometry needed to turn image coordinates back into screen points.
class ScreenFrame {
  /// PNG sized by [groundingImageSize]; used for element detection.
  final Uint8List png;

  /// Smaller JPEG of the same frame; shown to the reasoning agent.
  final Uint8List jpeg;
  final int imageWidth;
  final int imageHeight;

  /// Screen size in points (the coordinate space of the mouse).
  final int screenWidth;
  final int screenHeight;
  final DateTime capturedAt;

  ScreenFrame({
    required this.png,
    required this.jpeg,
    required this.imageWidth,
    required this.imageHeight,
    required this.screenWidth,
    required this.screenHeight,
    required this.capturedAt,
  });
}

class ScreenCaptureService {
  ScreenFrame? lastFrame;

  /// Captures the primary display. [jpegQuality] is 0.0 to 1.0.
  Future<ScreenFrame> capture({double jpegQuality = 0.8}) async {
    final screen = await NativeBridge.getScreenInfo();
    final raw = Platform.isWindows ? await NativeBridge.captureScreen() : null;
    final bytes = Platform.isWindows ? null : await _captureMainDisplay();
    if (bytes == null && raw == null) {
      throw StateError(Platform.isWindows
          ? 'The screen could not be captured.'
          : 'The screen could not be captured. Check that NextDesk has the '
              'Screen Recording permission in System Settings.');
    }

    final target = groundingImageSize(screen.width, screen.height);
    final quality = (jpegQuality.clamp(0.1, 1.0) * 100).round();
    final encoded = await Isolate.run(() {
      final decoded = raw != null
          ? img.Image.fromBytes(
              width: raw.width,
              height: raw.height,
              bytes: raw.bytes.buffer,
              bytesOffset: raw.bytes.offsetInBytes,
              numChannels: 4,
              order: img.ChannelOrder.bgra)
          : img.decodeImage(bytes!);
      if (decoded == null) throw StateError('Screenshot could not be decoded');
      final resized = img.copyResize(decoded,
          width: target.width,
          height: target.height,
          interpolation: img.Interpolation.average);
      final preview = img.copyResize(resized, width: resized.width * 2 ~/ 3);
      return (
        png: img.encodePng(resized, level: 1),
        jpeg: img.encodeJpg(preview, quality: quality),
      );
    });

    final frame = ScreenFrame(
      png: encoded.png,
      jpeg: encoded.jpeg,
      imageWidth: target.width,
      imageHeight: target.height,
      screenWidth: screen.width,
      screenHeight: screen.height,
      capturedAt: DateTime.now(),
    );
    lastFrame = frame;
    return frame;
  }

  /// Runs macOS `screencapture` on the main display into a temporary file.
  /// Unlike the screen_capturer package, this leaves the clipboard alone.
  Future<Uint8List?> _captureMainDisplay() async {
    final dir = await Directory.systemTemp.createTemp('nextdesk_');
    final file = File('${dir.path}/screen.png');
    try {
      // -x: no sound, -m: main display only, -t png: format.
      final result = await Process.run(
          '/usr/sbin/screencapture', ['-x', '-m', '-t', 'png', file.path]);
      if (result.exitCode != 0 || !await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } finally {
      await dir.delete(recursive: true);
    }
  }
}
