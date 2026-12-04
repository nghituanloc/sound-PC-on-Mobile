import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import '../protocol/sounds_protocol.dart';
import '../services/sounds_bridge.dart';

class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> with WidgetsBindingObserver {
  MobileScannerController? _controller;
  bool _handled = false;
  bool _ready = false;
  bool _preparing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prepare();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Sau khi mở Cài đặt cấp quyền rồi quay lại.
    if (state == AppLifecycleState.resumed &&
        !_ready &&
        _error != null &&
        _error!.contains('Cài đặt')) {
      _prepare();
    }
  }

  Future<void> _prepare() async {
    if (_preparing) return;
    _preparing = true;
    try {
      // Xin quyền trước, một nguồn duy nhất (permission_handler).
      // Không gọi native requestPermissions song song.
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      if (!mounted) return;

      if (!status.isGranted) {
        setState(() {
          _error = status.isPermanentlyDenied
              ? 'Cần quyền camera. Mở Cài đặt để cấp quyền.'
              : 'Chưa cấp quyền camera';
          _ready = false;
          _controller = null;
        });
        return;
      }

      // Nhả camera stream (nếu đang Cam) trước khi mở scanner.
      await SoundsBridge.pauseCameraForScan(true);
      if (!mounted) return;

      await _controller?.dispose();
      final controller = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
        facing: CameraFacing.back,
        autoStart: true,
      );
      setState(() {
        _controller = controller;
        _ready = true;
        _error = null;
      });
    } catch (e, st) {
      // ignore: avoid_print
      print('[QrScanPage] _prepare lỗi: $e\n$st');
      if (!mounted) return;
      setState(() {
        _error = 'Không mở được camera';
        _ready = false;
        _controller = null;
      });
    } finally {
      _preparing = false;
    }
  }

  Future<void> _openSettings() async {
    await openAppSettings();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    // Khôi phục cam stream nếu đang chạy.
    SoundsBridge.pauseCameraForScan(false);
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.isEmpty) continue;
      final parsed = SoundsProtocol.parsePairUri(raw);
      if (parsed == null) continue;
      _handled = true;
      Navigator.of(context).pop(raw);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Quét mã QR'),
        backgroundColor: const Color(0xFF102A43),
        foregroundColor: Colors.white,
      ),
      body: Stack(
        children: [
          if (_ready && _controller != null)
            MobileScanner(
              controller: _controller,
              onDetect: _onDetect,
              errorBuilder: (context, error, child) {
                // ignore: avoid_print
                print('[QrScanPage] MobileScanner lỗi: $error');
                return _ErrorPane(
                  message: 'Không mở được camera. Thử lại hoặc nhập mã tay.',
                  onRetry: () {
                    setState(() {
                      _controller?.dispose();
                      _controller = null;
                      _ready = false;
                      _error = null;
                    });
                    _prepare();
                  },
                );
              },
            )
          else if (_error != null)
            _ErrorPane(
              message: _error!,
              onRetry: _error!.contains('Cài đặt') ? _openSettings : _prepare,
              retryLabel:
                  _error!.contains('Cài đặt') ? 'Mở Cài đặt' : 'Thử lại',
            )
          else
            const Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: Colors.black54,
              padding: const EdgeInsets.all(16),
              child: const Text(
                'Hướng camera vào mã QR trên Sounds Host',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorPane extends StatelessWidget {
  const _ErrorPane({
    required this.message,
    required this.onRetry,
    this.retryLabel = 'Thử lại',
  });

  final String message;
  final VoidCallback onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onRetry,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xFF102A43),
              ),
              child: Text(retryLabel),
            ),
          ],
        ),
      ),
    );
  }
}
