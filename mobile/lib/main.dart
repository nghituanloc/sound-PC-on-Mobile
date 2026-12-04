import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'pages/qr_scan_page.dart';
import 'protocol/sounds_protocol.dart';
import 'services/sounds_bridge.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  runApp(const SoundsApp());
}

class SoundsApp extends StatelessWidget {
  const SoundsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sounds',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF243B53),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  bool _running = false;
  bool _busy = false;
  bool _startOnBoot = true;
  bool _speaker = true;
  bool _mic = false;
  bool _camera = false;
  bool _cameraFront = true;
  int _cameraRotation = 0;
  bool _usbTransport = false;
  bool _linked = false;
  String _status = 'Nhập mã rồi Bắt đầu';
  String _host = '';
  String _pairCode = '';
  int _frames = 0;
  int _lost = 0;
  int _micFrames = 0;
  int _camFrames = 0;
  Timer? _poll;
  final TextEditingController _pairController = TextEditingController();

  static const _ink = Color(0xFF102A43);
  static const _inkMid = Color(0xFF243B53);
  static const _inkSoft = Color(0xFF486581);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPrefsAndStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _pairController.dispose();
    super.dispose();
  }

  Future<void> _loadPrefsAndStatus() async {
    final boot = await SoundsBridge.getStartOnBoot();
    final savedCode = await SoundsBridge.getPairCode();
    final s = await SoundsBridge.getStatus();
    if (!mounted) return;
    final running = s['running'] == true;
    final sessionActive = s['sessionActive'] == true;
    final code = (s['pairCode'] as String?)?.isNotEmpty == true
        ? s['pairCode'] as String
        : savedCode;
    final transport = (s['transportMode'] as String?) ?? 'wifi';
    setState(() {
      _startOnBoot = boot;
      _usbTransport = transport == 'usb';
      _speaker = s['enableSpeaker'] as bool? ?? true;
      _mic = s['enableMic'] as bool? ?? false;
      _camera = s['enableCamera'] as bool? ?? false;
      _cameraFront = s['cameraFront'] as bool? ?? _cameraFront;
      _cameraRotation = s['cameraRotation'] as int? ?? _cameraRotation;
      _pairCode = code;
      _pairController.text = _pairCode;
      if (running) {
        _running = true;
        _linked = s['connected'] == true;
        final name = _hostName(s);
        _host = name ?? '';
        _status = _linked
            ? (name ?? 'Đã liên kết')
            : (_usbTransport ? 'Chờ PC (USB)' : 'Chờ PC');
        _startStatusPoll();
      } else if (code.isNotEmpty) {
        _status = sessionActive ? 'Đang khôi phục...' : 'Sẵn sàng';
      }
    });

    if (!running &&
        sessionActive &&
        code.length >= SoundsProtocol.pairCodeLength &&
        (_speaker || _mic || _camera) &&
        Platform.isAndroid) {
      await _resumeSavedSession(code);
    }
  }

  String? _hostName(Map<String, dynamic> s) {
    final h = (s['hostName'] as String?)?.trim();
    if (h == null || h.isEmpty) return null;
    return h;
  }

  Future<void> _resumeSavedSession(String code) async {
    if (_busy || _running) return;
    setState(() => _busy = true);
    try {
      await SoundsBridge.setPairCode(code);
      await SoundsBridge.startReceiver(
        deviceName: Platform.localHostname,
        enableSpeaker: _speaker,
        enableMic: _mic,
        enableCamera: _camera,
        pairCode: code,
      );
      await WakelockPlus.enable();
      if (_speaker) await SoundsBridge.forceSpeaker();
      _startStatusPoll();
      if (!mounted) return;
      setState(() {
        _running = true;
        _linked = false;
        _pairCode = code;
        _status = _usbTransport ? 'Chờ PC (USB)' : 'Chờ PC';
      });
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _resumeSavedSession lỗi: $e');
      if (mounted) setState(() => _status = 'Không khôi phục được');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startStatusPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(
        const Duration(milliseconds: 400), (_) => _refreshStatus());
  }

  Future<void> _savePairCode(String raw) async {
    final normalized = raw
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (normalized.length < 4) {
      setState(() => _status = 'Mã chưa đủ');
      return;
    }
    try {
      final saved = await SoundsBridge.setPairCode(normalized);
      setState(() {
        _pairCode = saved;
        _pairController.text = saved;
        _status = 'Đã lưu mã';
      });
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _savePairCode lỗi: $e');
      setState(() => _status = 'Không lưu được mã');
    }
  }

  Future<void> _scanQr() async {
    final uri = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanPage()),
    );
    if (uri == null || !mounted) return;
    try {
      final parsed = await SoundsBridge.parsePairUri(uri);
      final code = (parsed['pairCode'] as String?) ?? '';
      if (code.isEmpty) {
        final local = SoundsProtocol.parsePairUri(uri);
        if (local == null) {
          setState(() => _status = 'QR không hợp lệ');
          return;
        }
        await _savePairCode(local.code);
        return;
      }
      setState(() {
        _pairCode = code;
        _pairController.text = code;
        _status = 'Đã quét mã';
      });
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _scanQr lỗi: $e');
      setState(() => _status = 'Quét QR lỗi');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_running && _speaker && state == AppLifecycleState.resumed) {
      SoundsBridge.forceSpeaker();
      _refreshStatus();
    }
  }

  Future<void> _toggleBoot(bool value) async {
    setState(() => _startOnBoot = value);
    try {
      await SoundsBridge.setStartOnBoot(value);
      if (value) await SoundsBridge.requestBatteryOptimization();
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _toggleBoot lỗi: $e');
    }
  }

  Future<void> _onChannelChanged() async {
    try {
      if (_running) {
        await SoundsBridge.updateChannels(
          enableSpeaker: _speaker,
          enableMic: _mic,
          enableCamera: _camera,
        );
      } else {
        await SoundsBridge.saveSessionChannels(
          enableSpeaker: _speaker,
          enableMic: _mic,
          enableCamera: _camera,
        );
      }
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] updateChannels lỗi: $e');
    }
  }

  Future<void> _toggle() async {
    if (_busy) return;
    if (!_speaker && !_mic && !_camera) {
      setState(() => _status = 'Bật ít nhất một kênh');
      return;
    }
    final code = _pairController.text
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (!_running && code.length < SoundsProtocol.pairCodeLength) {
      setState(() => _status = 'Nhập đủ 8 ký tự');
      return;
    }
    setState(() => _busy = true);
    try {
      if (_running) {
        await SoundsBridge.stopReceiver();
        await WakelockPlus.disable();
        _poll?.cancel();
        setState(() {
          _running = false;
          _linked = false;
          _status = 'Đã dừng';
          _host = '';
        });
      } else {
        if (!Platform.isAndroid) {
          setState(() => _status = 'Chỉ hỗ trợ Android');
          return;
        }
        await SoundsBridge.setPairCode(code);
        setState(() => _pairCode = code);
        await SoundsBridge.startReceiver(
          deviceName: Platform.localHostname,
          enableSpeaker: _speaker,
          enableMic: _mic,
          enableCamera: _camera,
          pairCode: code,
        );
        await WakelockPlus.enable();
        if (_speaker) await SoundsBridge.forceSpeaker();
        if (_startOnBoot) await SoundsBridge.requestBatteryOptimization();
        _startStatusPoll();
        setState(() {
          _running = true;
          _linked = false;
          _status = _usbTransport ? 'Chờ PC (USB)' : 'Chờ PC';
        });
      }
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _toggle lỗi: $e');
      setState(() => _status = 'Lỗi kết nối');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setTransport(bool usb) async {
    setState(() => _usbTransport = usb);
    try {
      await SoundsBridge.setTransportMode(usb ? 'usb' : 'wifi');
      if (!_running) {
        setState(() => _status = usb ? 'Chế độ USB' : 'Chế độ WiFi');
      }
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _setTransport lỗi: $e');
    }
  }

  Future<void> _refreshStatus() async {
    final s = await SoundsBridge.getStatus();
    if (!mounted) return;
    setState(() {
      final name = (s['hostName'] as String?) ?? '';
      _host = name;
      _frames = (s['frames'] as int?) ?? 0;
      _lost = (s['lost'] as int?) ?? 0;
      _micFrames = (s['micFrames'] as int?) ?? 0;
      _camFrames = (s['camFrames'] as int?) ?? 0;
      _cameraFront = s['cameraFront'] as bool? ?? _cameraFront;
      _cameraRotation = s['cameraRotation'] as int? ?? _cameraRotation;
      _usbTransport = (s['transportMode'] as String?) == 'usb';
      final serviceRunning = s['running'] == true;
      final linked = s['connected'] == true;
      if (serviceRunning != _running) _running = serviceRunning;
      if (serviceRunning) {
        _speaker = s['enableSpeaker'] as bool? ?? _speaker;
        _mic = s['enableMic'] as bool? ?? _mic;
        _camera = s['enableCamera'] as bool? ?? _camera;
      }
      _linked = linked && serviceRunning;
      if (_linked) {
        _status = name.isEmpty ? 'Đã liên kết' : name;
      } else if (_running) {
        _status = name.isNotEmpty
            ? 'Mất kết nối'
            : (_usbTransport ? 'Chờ PC (USB)' : 'Chờ PC');
      }
    });
  }

  Widget _seg({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Material(
        color: selected
            ? Colors.white.withValues(alpha: 0.22)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: selected ? 1 : 0.65),
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                fontSize: 14,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _switchRow({
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      hoverColor: Colors.transparent,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      title: Text(
        title,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.95),
          fontSize: 16,
          fontWeight: FontWeight.w500,
        ),
      ),
      value: value,
      activeThumbColor: Colors.white,
      activeTrackColor: const Color(0xFF627D98),
      onChanged: (v) async {
        if (_running && !v) {
          final remain =
              (_speaker ? 1 : 0) + (_mic ? 1 : 0) + (_camera ? 1 : 0);
          if (remain - 1 <= 0) {
            setState(() => _status = 'Giữ ít nhất một kênh');
            return;
          }
        }
        onChanged(v);
        await _onChannelChanged();
      },
    );
  }

  Widget _outlineBtn({
    required String label,
    required VoidCallback? onPressed,
  }) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        side: BorderSide(color: Colors.white.withValues(alpha: 0.4)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Text(label),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Color linkColor;
    if (_linked) {
      linkColor = const Color(0xFF3EBD93);
    } else if (_running) {
      linkColor = const Color(0xFFF0B429);
    } else {
      linkColor = Colors.white38;
    }
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_ink, _inkMid, _inkSoft],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Sounds',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 40,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -1,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: linkColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          _status,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Mã ghép',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _pairController,
                                enabled: !_running,
                                maxLength: 12,
                                textCapitalization:
                                    TextCapitalization.characters,
                                style: const TextStyle(
                                  color: Colors.white,
                                  letterSpacing: 3,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 18,
                                ),
                                decoration: InputDecoration(
                                  counterText: '',
                                  hintText: 'Từ PC',
                                  hintStyle: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.35),
                                    letterSpacing: 0,
                                    fontWeight: FontWeight.w500,
                                    fontSize: 15,
                                  ),
                                  filled: true,
                                  fillColor:
                                      Colors.white.withValues(alpha: 0.12),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide.none,
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 14,
                                  ),
                                ),
                                onSubmitted: _savePairCode,
                              ),
                            ),
                            const SizedBox(width: 10),
                            _outlineBtn(
                              label: 'Quét',
                              onPressed: _running ? null : _scanQr,
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Text(
                          'Mạng',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              _seg(
                                label: 'WiFi',
                                selected: !_usbTransport,
                                onTap: () => _setTransport(false),
                              ),
                              _seg(
                                label: 'USB',
                                selected: _usbTransport,
                                onTap: () => _setTransport(true),
                              ),
                            ],
                          ),
                        ),
                        if (_usbTransport) ...[
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: _outlineBtn(
                              label: 'Mở USB tethering',
                              onPressed: () =>
                                  SoundsBridge.openUsbTetherSettings(),
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        _switchRow(
                          title: 'Loa',
                          value: _speaker,
                          onChanged: (v) => setState(() => _speaker = v),
                        ),
                        _switchRow(
                          title: 'Mic',
                          value: _mic,
                          onChanged: (v) => setState(() => _mic = v),
                        ),
                        _switchRow(
                          title: 'Camera',
                          value: _camera,
                          onChanged: (v) => setState(() => _camera = v),
                        ),
                        if (_camera) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: _outlineBtn(
                                  label: _cameraFront ? 'Camera trước' : 'Camera sau',
                                  onPressed: () async {
                                    try {
                                      await SoundsBridge.toggleCameraFacing();
                                      setState(
                                          () => _cameraFront = !_cameraFront);
                                    } catch (e) {
                                      // ignore: avoid_print
                                      print('[HomePage] đổi camera lỗi: $e');
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _outlineBtn(
                                  label: 'Xoay $_cameraRotation°',
                                  onPressed: () async {
                                    try {
                                      await SoundsBridge.rotateCamera();
                                      setState(() {
                                        _cameraRotation =
                                            (_cameraRotation + 90) % 360;
                                      });
                                    } catch (e) {
                                      // ignore: avoid_print
                                      print('[HomePage] xoay camera lỗi: $e');
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 4),
                        _switchRow(
                          title: 'Mở cùng máy',
                          value: _startOnBoot,
                          onChanged: _toggleBoot,
                        ),
                        if (_running) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Loa $_frames  Mic $_micFrames  Cam $_camFrames',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.5),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: FilledButton(
                    onPressed: _busy ? null : _toggle,
                    style: FilledButton.styleFrom(
                      backgroundColor:
                          _running ? const Color(0xFFD64545) : Colors.white,
                      foregroundColor: _running ? Colors.white : _ink,
                      disabledBackgroundColor:
                          Colors.white.withValues(alpha: 0.4),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      _running ? 'Dừng' : 'Bắt đầu',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
