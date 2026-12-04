import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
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
  List<String> _audioSelected = const ['builtin'];
  List<Map<String, dynamic>> _audioOutputs = const [];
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
    final outs = await SoundsBridge.getAudioOutputs();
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
      _audioSelected = _parseAudioSelected(s['audioOutputs']) ??
          ((s['audioOutput'] as String?) != null
              ? [(s['audioOutput'] as String)]
              : const ['builtin']);
      _audioOutputs = outs;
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

  /// Xin quyền mic/camera từ Flutter trước native, tránh hai dialog chồng nhau.
  Future<bool> _ensureMediaPermissions({
    required bool mic,
    required bool camera,
  }) async {
    final need = <Permission>[];
    if (mic) need.add(Permission.microphone);
    if (camera) need.add(Permission.camera);
    if (need.isEmpty) return true;

    final statuses = await need.request();
    for (final p in need) {
      final s = statuses[p];
      if (s == null || !s.isGranted) {
        // ignore: avoid_print
        print('[HomePage] chưa cấp quyền $p status=$s');
        return false;
      }
    }
    return true;
  }

  Future<void> _onChannelChanged() async {
    try {
      if (_running) {
        final ok = await _ensureMediaPermissions(mic: _mic, camera: _camera);
        if (!ok) {
          if (!mounted) return;
          setState(() => _status = 'Cần cấp quyền Mic/Camera trong Cài đặt');
          return;
        }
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
        // Cập nhật UI ngay — service dừng nền, không chờ đóng camera/socket.
        _poll?.cancel();
        setState(() {
          _running = false;
          _linked = false;
          _busy = false;
          _status = 'Đã dừng';
          _host = '';
        });
        unawaited(SoundsBridge.stopReceiver());
        unawaited(WakelockPlus.disable());
        return;
      }

      if (!Platform.isAndroid) {
        setState(() => _status = 'Chỉ hỗ trợ Android');
        return;
      }
      final permitted = await _ensureMediaPermissions(
        mic: _mic,
        camera: _camera,
      );
      if (!permitted) {
        setState(() {
          _busy = false;
          _status = 'Cần cấp quyền Mic/Camera trong Cài đặt';
        });
        return;
      }
      await SoundsBridge.setPairCode(code);
      setState(() {
        _pairCode = code;
        _running = true;
        _linked = false;
        _busy = false;
        _status = _usbTransport ? 'Chờ PC (USB)' : 'Chờ PC';
      });
      _startStatusPoll();
      // Service khởi động nền; tối ưu pin hỏi sau để không kẹt nút Bắt đầu.
      unawaited(() async {
        try {
          await SoundsBridge.startReceiver(
            deviceName: Platform.localHostname,
            enableSpeaker: _speaker,
            enableMic: _mic,
            enableCamera: _camera,
            pairCode: code,
          );
          unawaited(WakelockPlus.enable());
          if (_speaker) unawaited(SoundsBridge.forceSpeaker());
          if (_startOnBoot) {
            unawaited(SoundsBridge.requestBatteryOptimization());
          }
        } catch (e) {
          // ignore: avoid_print
          print('[HomePage] startReceiver nền lỗi: $e');
          if (!mounted) return;
          setState(() {
            _running = false;
            _status = 'Lỗi kết nối';
          });
          _poll?.cancel();
        }
      }());
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _toggle lỗi: $e');
      setState(() => _status = 'Lỗi kết nối');
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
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

  List<String>? _parseAudioSelected(dynamic raw) {
    if (raw is! List) return null;
    final list = raw.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    return list.isEmpty ? null : list;
  }

  Future<void> _setAudioOutput(String mode) async {
    try {
      final selected = await SoundsBridge.setAudioOutput(mode);
      final outs = await SoundsBridge.getAudioOutputs();
      if (!mounted) return;
      setState(() {
        _audioSelected = selected.isEmpty ? const ['builtin'] : selected;
        _audioOutputs = outs;
      });
      if (_running && _speaker) {
        unawaited(SoundsBridge.forceSpeaker());
      }
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _setAudioOutput lỗi: $e');
    }
  }

  Future<void> _refreshAudioOutputs() async {
    try {
      final outs = await SoundsBridge.getAudioOutputs();
      if (!mounted) return;
      final selected = outs
          .where((o) => o['selected'] == true)
          .map((o) => (o['id'] as String?) ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      setState(() {
        _audioOutputs = outs;
        if (selected.isNotEmpty) _audioSelected = selected;
      });
    } catch (e) {
      // ignore: avoid_print
      print('[HomePage] _refreshAudioOutputs lỗi: $e');
    }
  }

  int _statusPollCount = 0;

  Future<void> _refreshStatus() async {
    final s = await SoundsBridge.getStatus();
    if (!mounted) return;
    _statusPollCount++;
    if (_speaker && _statusPollCount % 8 == 0) {
      // ~3.2s: cập nhật danh sách khi cắm/rút BT, tai nghe
      unawaited(_refreshAudioOutputs());
    }
    setState(() {
      final name = (s['hostName'] as String?) ?? '';
      _host = name;
      _cameraFront = s['cameraFront'] as bool? ?? _cameraFront;
      _cameraRotation = s['cameraRotation'] as int? ?? _cameraRotation;
      _usbTransport = (s['transportMode'] as String?) == 'usb';
      final outsSel = _parseAudioSelected(s['audioOutputs']);
      if (outsSel != null) _audioSelected = outsSel;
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

  Widget _audioOutChip({
    required String id,
    required String label,
    required bool selected,
    required bool available,
  }) {
    final active = selected && available;
    return Material(
      color: active
          ? Colors.white.withValues(alpha: 0.22)
          : Colors.white.withValues(alpha: available ? 0.08 : 0.04),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: available ? () => _setAudioOutput(id) : null,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(
                alpha: available ? (active ? 1 : 0.75) : 0.35,
              ),
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              fontSize: 13,
            ),
          ),
        ),
      ),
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
                          onChanged: (v) {
                            setState(() => _speaker = v);
                            if (v) _refreshAudioOutputs();
                          },
                        ),
                        if (_speaker) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Phát qua',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.7),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final o in (_audioOutputs.isEmpty
                                  ? const [
                                      {
                                        'id': 'builtin',
                                        'label': 'Loa máy',
                                        'selected': true,
                                        'available': true,
                                      },
                                    ]
                                  : _audioOutputs))
                                _audioOutChip(
                                  id: (o['id'] as String?) ?? 'builtin',
                                  label: (o['label'] as String?) ?? 'Loa máy',
                                  selected: _audioSelected.contains(
                                        (o['id'] as String?) ?? '',
                                      ) ||
                                      o['selected'] == true,
                                  available: o['available'] != false,
                                ),
                            ],
                          ),
                        ],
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
