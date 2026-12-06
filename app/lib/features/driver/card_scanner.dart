import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/ui/theme.dart';

/// Builds the camera view; it calls `onCode` once with the first QR it reads.
/// Tests override [scanCodeSourceProvider] with a fake (no platform channel).
typedef ScanCodeSource = Widget Function(ValueChanged<String> onCode);

final scanCodeSourceProvider = Provider<ScanCodeSource>(
  (ref) =>
      (onCode) => CameraCodeScanner(onCode: onCode),
);

/// One-shot QR scanner. Reports the first code and stops the camera; the
/// parent removes this widget to show the result and builds a fresh one for
/// the next card, so only one controller is ever alive.
class CameraCodeScanner extends StatefulWidget {
  const CameraCodeScanner({super.key, required this.onCode});

  final ValueChanged<String> onCode;

  @override
  State<CameraCodeScanner> createState() => _CameraCodeScannerState();
}

class _CameraCodeScannerState extends State<CameraCodeScanner> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
    facing: CameraFacing.back,
  );

  /// `noDuplicates` can still report again before `stop()` finishes.
  bool _handled = false;

  Future<void> _detect(BarcodeCapture capture) async {
    final code = capture.barcodes.firstOrNull?.rawValue;
    if (_handled || code == null || code.isEmpty) return;
    _handled = true;
    await _controller.stop();
    widget.onCode(code);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
          controller: _controller,
          onDetect: _detect,
          errorBuilder: (context, error) => ScannerErrorView(
            permissionDenied:
                error.errorCode == MobileScannerErrorCode.permissionDenied,
          ),
        ),
        IgnorePointer(
          child: Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The camera cannot run: no permission (with a way to Settings) or another
/// camera failure.
class ScannerErrorView extends StatelessWidget {
  const ScannerErrorView({
    super.key,
    required this.permissionDenied,
    this.openSettings = Geolocator.openAppSettings,
  });

  final bool permissionDenied;
  final Future<bool> Function() openSettings;

  @override
  Widget build(BuildContext context) {
    final c = context.ctms;
    return ColoredBox(
      color: c.bg,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const Key('scanner-error'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.no_photography_outlined, size: 56, color: c.muted),
              const SizedBox(height: 12),
              Text(
                permissionDenied
                    ? 'Camera permission is needed to scan bus cards. Allow '
                          'it in Settings, then come back.'
                    : 'The camera could not start. Close other camera apps '
                          'and try again.',
                textAlign: TextAlign.center,
                style: CtmsText.ui(context, 16),
              ),
              if (permissionDenied) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('scanner-open-settings'),
                  onPressed: openSettings,
                  icon: const Icon(Icons.settings_outlined),
                  label: const Text('Open settings'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
