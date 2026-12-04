import 'package:flutter/services.dart';

class SoundsBridge {
  static const MethodChannel _channel = MethodChannel('com.sounds.mobile/audio');

  static Future<void> startReceiver({
    required String deviceName,
    required bool enableSpeaker,
    required bool enableMic,
    required bool enableCamera,
    required String pairCode,
  }) async {
    try {
      await _channel.invokeMethod('startReceiver', {
        'deviceName': deviceName,
        'enableSpeaker': enableSpeaker,
        'enableMic': enableMic,
        'enableCamera': enableCamera,
        'pairCode': pairCode,
      });
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] startReceiver lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<String> setPairCode(String pairCode) async {
    try {
      final v = await _channel.invokeMethod<String>('setPairCode', {
        'pairCode': pairCode,
      });
      return v ?? pairCode;
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] setPairCode lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<String> getPairCode() async {
    try {
      final v = await _channel.invokeMethod<String>('getPairCode');
      return v ?? '';
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] getPairCode lỗi: $e\n$st');
      return '';
    }
  }

  static Future<Map<String, dynamic>> parsePairUri(String uri) async {
    try {
      final result = await _channel.invokeMethod<Map>('parsePairUri', {
        'uri': uri,
      });
      if (result == null) return {};
      return Map<String, dynamic>.from(result);
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] parsePairUri lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<void> updateChannels({
    required bool enableSpeaker,
    required bool enableMic,
    required bool enableCamera,
  }) async {
    try {
      await _channel.invokeMethod('updateChannels', {
        'enableSpeaker': enableSpeaker,
        'enableMic': enableMic,
        'enableCamera': enableCamera,
      });
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] updateChannels lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<void> saveSessionChannels({
    required bool enableSpeaker,
    required bool enableMic,
    required bool enableCamera,
  }) async {
    try {
      await _channel.invokeMethod('saveSessionChannels', {
        'enableSpeaker': enableSpeaker,
        'enableMic': enableMic,
        'enableCamera': enableCamera,
      });
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] saveSessionChannels lỗi: $e\n$st');
    }
  }

  static Future<void> stopReceiver() async {
    try {
      await _channel.invokeMethod('stopReceiver');
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] stopReceiver lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<Map<String, dynamic>> getStatus() async {
    try {
      final result = await _channel.invokeMethod<Map>('getStatus');
      if (result == null) return {};
      return Map<String, dynamic>.from(result);
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] getStatus lỗi: $e\n$st');
      return {};
    }
  }

  static Future<void> forceSpeaker() async {
    try {
      await _channel.invokeMethod('forceSpeaker');
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] forceSpeaker lỗi: $e\n$st');
    }
  }

  /// Tạm nhả camera stream để quét QR (tránh chiếm camera trên bản release).
  static Future<void> pauseCameraForScan(bool pause) async {
    try {
      await _channel.invokeMethod('pauseCameraForScan', {'pause': pause});
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] pauseCameraForScan lỗi: $e\n$st');
    }
  }

  static Future<List<Map<String, dynamic>>> getAudioOutputs() async {
    try {
      final result = await _channel.invokeMethod<List>('getAudioOutputs');
      if (result == null) return [];
      return result
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] getAudioOutputs lỗi: $e\n$st');
      return [];
    }
  }

  static Future<String> getAudioOutput() async {
    try {
      final v = await _channel.invokeMethod<String>('getAudioOutput');
      return v ?? 'builtin';
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] getAudioOutput lỗi: $e\n$st');
      return 'builtin';
    }
  }

  /// Toggle thiết bị trong tập phát đồng thời. Trả về danh sách id đang chọn.
  static Future<List<String>> setAudioOutput(String mode) async {
    try {
      final v = await _channel.invokeMethod('setAudioOutput', {
        'mode': mode,
      });
      if (v is List) {
        return v.map((e) => e.toString()).toList();
      }
      if (v is String) return [v];
      return [mode];
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] setAudioOutput lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<void> setStartOnBoot(bool enabled) async {
    try {
      await _channel.invokeMethod('setStartOnBoot', {'enabled': enabled});
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] setStartOnBoot lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<bool> getStartOnBoot() async {
    try {
      final v = await _channel.invokeMethod<bool>('getStartOnBoot');
      return v ?? true;
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] getStartOnBoot lỗi: $e\n$st');
      return true;
    }
  }

  static Future<void> requestBatteryOptimization() async {
    try {
      await _channel.invokeMethod('requestBatteryOptimization');
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] requestBatteryOptimization lỗi: $e\n$st');
    }
  }

  static Future<void> setCameraFacing({required bool front}) async {
    try {
      await _channel.invokeMethod('setCameraFacing', {'front': front});
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] setCameraFacing lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<void> toggleCameraFacing() async {
    try {
      await _channel.invokeMethod('toggleCameraFacing');
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] toggleCameraFacing lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<void> rotateCamera() async {
    try {
      await _channel.invokeMethod('rotateCamera');
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] rotateCamera lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<void> setCameraRotation(int degrees) async {
    try {
      await _channel.invokeMethod('setCameraRotation', {'degrees': degrees});
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] setCameraRotation lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<String> setTransportMode(String mode) async {
    try {
      final v = await _channel.invokeMethod<String>('setTransportMode', {
        'mode': mode,
      });
      return v ?? mode;
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] setTransportMode lỗi: $e\n$st');
      rethrow;
    }
  }

  static Future<String> getTransportMode() async {
    try {
      final v = await _channel.invokeMethod<String>('getTransportMode');
      return v ?? 'wifi';
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] getTransportMode lỗi: $e\n$st');
      return 'wifi';
    }
  }

  static Future<void> openUsbTetherSettings() async {
    try {
      await _channel.invokeMethod('openUsbTetherSettings');
    } catch (e, st) {
      // ignore: avoid_print
      print('[SoundsBridge] openUsbTetherSettings lỗi: $e\n$st');
    }
  }
}
