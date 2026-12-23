import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import 'inbox.dart';

typedef PairingInvite = ({Uri server, String code});

PairingInvite? parsePairingInvite(String? raw) {
  if (raw == null || raw.length > 4096) return null;
  try {
    final data = jsonDecode(raw);
    if (data case {'url': String url, 'code': String code}) {
      if (validPairingCode(code)) return (server: serverUri(url), code: code);
    }
  } on FormatException {
    return null;
  }
  return null;
}

class ScanView extends StatefulWidget {
  const ScanView({super.key});

  @override
  State<ScanView> createState() => _ScanViewState();
}

class _ScanViewState extends State<ScanView> {
  bool _reading = false;
  bool _done = false;
  String? _message;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _notify(String text) {
    if (_message == text) return;
    _timer?.cancel();
    setState(() => _message = text);
    _timer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _message = null);
    });
  }

  void _read(BarcodeCapture? capture, {bool photo = false}) {
    if (!mounted ||
        _done ||
        (_reading && !photo) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final codes = capture?.barcodes.where(
      (b) => b.format == BarcodeFormat.qrCode,
    );
    if (codes == null || codes.isEmpty) {
      if (photo) _notify('图片中未找到二维码，请重新选择');
      return;
    }
    final invites =
        codes
            .map((b) => parsePairingInvite(b.rawValue))
            .whereType<PairingInvite>()
            .toSet();
    if (invites.isEmpty) {
      _notify('未识别到有效的羽铃配对码');
    } else if (invites.length > 1) {
      _notify('发现多个配对码，请只保留一个');
    } else {
      _done = true;
      Navigator.pop(context, invites.single);
    }
  }

  Future<void> _pickImage() async {
    if (_reading || _done) return;
    _timer?.cancel();
    setState(() {
      _reading = true;
      _message = null;
    });
    try {
      final image = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        requestFullMetadata: false,
      );
      if (image == null || !mounted) return;
      // Analyze the entire image even when the camera has no permission.
      final result = await MobileScannerPlatform.instance.analyzeImage(
        image.path,
        formats: const [BarcodeFormat.qrCode],
      );
      _read(result, photo: true);
    } on Exception {
      if (mounted) _notify('无法读取图片，请重新选择');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light.copyWith(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
    child: Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final side = math.min(340.0, size.shortestSide * .72);
          final frame = Rect.fromCenter(
            center: size.center(Offset.zero),
            width: side,
            height: side,
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              MobileScanner(
                scanWindow: frame,
                onDetect: _read,
                errorBuilder: (context, error, _) {
                  final denied =
                      error.errorCode ==
                      MobileScannerErrorCode.permissionDenied;
                  return Center(
                    child: SizedBox(
                      width: side - 32,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.no_photography_outlined,
                            color: Colors.white70,
                            size: 32,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            denied ? '允许使用相机即可扫码，也可以从相册选取' : '相机不可用，请从相册选取',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white),
                          ),
                          if (denied)
                            TextButton(
                              onPressed: openAppSettings,
                              child: const Text(
                                '打开设置',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              IgnorePointer(child: CustomPaint(painter: _ScanFrame(frame))),
              if (_message != null)
                Positioned(
                  top: math.min(frame.bottom + 20, size.height - 54),
                  left: 12,
                  right: 12,
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 9,
                        ),
                        child: Text(
                          _message!,
                          semanticsLabel: _message,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              SafeArea(
                minimum: const EdgeInsets.fromLTRB(16, 12, 24, 28),
                child: Stack(
                  children: [
                    Align(
                      alignment: Alignment.topLeft,
                      child: IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black45,
                          foregroundColor: Colors.white,
                        ),
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                    Align(
                      alignment: Alignment.bottomRight,
                      child: IconButton.filledTonal(
                        tooltip: '从相册选取',
                        style: IconButton.styleFrom(
                          fixedSize: const Size.square(60),
                        ),
                        onPressed: _reading ? null : _pickImage,
                        icon:
                            _reading
                                ? const SizedBox.square(
                                  dimension: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                  ),
                                )
                                : const Icon(
                                  Icons.photo_library_outlined,
                                  size: 28,
                                ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _ScanFrame extends CustomPainter {
  const _ScanFrame(this.frame);
  final Rect frame;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = Radius.circular(18);
    final window = RRect.fromRectAndRadius(frame, radius);
    final mask =
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(Offset.zero & size)
          ..addRRect(window);
    canvas.drawPath(mask, Paint()..color = Colors.black54);
    final stroke =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..color = Colors.white38;
    canvas.drawRRect(window, stroke..strokeWidth = 1);
    stroke
      ..color = Colors.white
      ..strokeWidth = 4;
    final half = frame.width / 2;
    final corner =
        Path()
          ..moveTo(-half, -half + 42)
          ..lineTo(-half, -half + radius.y)
          ..arcToPoint(Offset(-half + radius.x, -half), radius: radius)
          ..lineTo(-half + 42, -half);
    canvas.save();
    canvas.translate(frame.center.dx, frame.center.dy);
    for (var i = 0; i < 4; i++) {
      canvas.drawPath(corner, stroke);
      canvas.rotate(math.pi / 2);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScanFrame oldDelegate) => frame != oldDelegate.frame;
}
