package com.sounds.sounds_mobile

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var speakerRouter: SpeakerRouter? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        speakerRouter = SpeakerRouter(this)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "startReceiver" -> {
                            val name = call.argument<String>("deviceName") ?: "Android"
                            val speaker = call.argument<Boolean>("enableSpeaker") ?: true
                            val mic = call.argument<Boolean>("enableMic") ?: false
                            val camera = call.argument<Boolean>("enableCamera") ?: false
                            val pairCode = call.argument<String>("pairCode")
                                ?: Prefs.pairCode(this)
                            if (SoundsCrypto.normalizeCode(pairCode).length < 4) {
                                result.error("PAIR_REQUIRED", "Cần mã ghép cặp 8 ký tự từ PC", null)
                                return@setMethodCallHandler
                            }
                            Prefs.setDeviceName(this, name)
                            Prefs.setRunInBackground(this, true)
                            Prefs.setSessionActive(this, true)
                            Prefs.setEnableSpeaker(this, speaker)
                            Prefs.setEnableMic(this, mic)
                            Prefs.setEnableCamera(this, camera)
                            Prefs.setPairCode(this, pairCode)
                            SoundsCrypto.setPairCode(pairCode)
                            ensureRuntimePermissions(mic, camera)
                            startMediaService(name, speaker, mic, camera, Prefs.pairCode(this))
                            // Routing loa để service xử lý; tránh block MethodChannel.
                            if (speaker) {
                                window.decorView.post {
                                    try {
                                        speakerRouter?.startWatching()
                                        speakerRouter?.applyRouting(micActive = mic, force = true)
                                    } catch (e: Exception) {
                                        Log.e(TAG, "applyRouting sau start lỗi", e)
                                    }
                                }
                            }
                            Log.i(TAG, "startReceiver speaker=$speaker mic=$mic camera=$camera")
                            result.success(null)
                        }
                        "setPairCode" -> {
                            val code = call.argument<String>("pairCode") ?: ""
                            val normalized = SoundsCrypto.normalizeCode(code)
                            if (normalized.length < 4) {
                                result.error("PAIR_INVALID", "Mã ghép cặp không hợp lệ", null)
                                return@setMethodCallHandler
                            }
                            Prefs.setPairCode(this, normalized)
                            SoundsCrypto.setPairCode(normalized)
                            Log.i(TAG, "setPairCode len=${normalized.length}")
                            result.success(normalized)
                        }
                        "getPairCode" -> result.success(Prefs.pairCode(this))
                        "parsePairUri" -> {
                            val uri = call.argument<String>("uri") ?: ""
                            val parsed = SoundsCrypto.parsePairUri(uri)
                            if (parsed == null) {
                                result.error("PAIR_URI", "QR không hợp lệ", null)
                            } else {
                                Prefs.setPairCode(this, parsed.first)
                                SoundsCrypto.setPairCode(parsed.first)
                                result.success(
                                    mapOf(
                                        "pairCode" to parsed.first,
                                        "hostIp" to (parsed.second ?: "")
                                    )
                                )
                            }
                        }
                        "updateChannels" -> {
                            val speaker = call.argument<Boolean>("enableSpeaker") ?: Prefs.enableSpeaker(this)
                            val mic = call.argument<Boolean>("enableMic") ?: Prefs.enableMic(this)
                            val camera = call.argument<Boolean>("enableCamera") ?: Prefs.enableCamera(this)
                            Prefs.setEnableSpeaker(this, speaker)
                            Prefs.setEnableMic(this, mic)
                            Prefs.setEnableCamera(this, camera)
                            ensureRuntimePermissions(mic, camera)
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_UPDATE_CHANNELS
                                putExtra(AudioStreamService.EXTRA_ENABLE_SPEAKER, speaker)
                                putExtra(AudioStreamService.EXTRA_ENABLE_MIC, mic)
                                putExtra(AudioStreamService.EXTRA_ENABLE_CAMERA, camera)
                            }
                            startService(intent)
                            result.success(null)
                        }
                        "stopReceiver" -> {
                            Prefs.setRunInBackground(this, false)
                            Prefs.setSessionActive(this, false)
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_STOP
                            }
                            startService(intent)
                            // Trả lời Flutter ngay; stopWatching không chặn MethodChannel.
                            result.success(null)
                            window.decorView.post {
                                try {
                                    speakerRouter?.stopWatching()
                                } catch (e: Exception) {
                                    Log.e(TAG, "stopWatching lỗi", e)
                                }
                            }
                            Log.i(TAG, "stopReceiver")
                        }
                        "forceSpeaker" -> {
                            window.decorView.post {
                                try {
                                    speakerRouter?.forceSpeaker(micActive = Prefs.enableMic(this))
                                } catch (e: Exception) {
                                    Log.e(TAG, "forceSpeaker lỗi", e)
                                }
                            }
                            result.success(null)
                        }
                        "pauseCameraForScan" -> {
                            // Không xin quyền ở đây: tránh xung đột với permission_handler
                            // / MobileScanner (hai dialog quyền cùng lúc → thất bại).
                            val pause = call.argument<Boolean>("pause") ?: true
                            Thread({
                                try {
                                    AudioStreamService.instance?.pauseCameraForScanBlocking(pause)
                                    if (pause) {
                                        // Cho HAL camera kịp nhả trước khi scanner mở.
                                        Thread.sleep(250)
                                    }
                                    runOnUiThread { result.success(null) }
                                } catch (e: Exception) {
                                    Log.e(TAG, "pauseCameraForScan lỗi", e)
                                    runOnUiThread { result.success(null) }
                                }
                            }, "sounds-pause-cam").start()
                        }
                        "getAudioOutputs" -> {
                            val router = speakerRouter ?: SpeakerRouter(this)
                            result.success(router.listOutputs())
                        }
                        "getAudioOutput" -> result.success(Prefs.audioOutput(this))
                        "getAudioOutputsSelected" ->
                            result.success(Prefs.audioOutputs(this).toList())
                        "setAudioOutput" -> {
                            // Toggle multiselect: chạm chip bật/tắt thiết bị.
                            val mode = call.argument<String>("mode") ?: Prefs.AUDIO_OUT_BUILTIN
                            val selected = Prefs.toggleAudioOutput(this, mode)
                            speakerRouter?.applyRouting(
                                micActive = Prefs.enableMic(this),
                                force = true
                            )
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_UPDATE_AUDIO_OUT
                            }
                            startService(intent)
                            Log.i(TAG, "toggleAudioOutput → $selected")
                            result.success(selected.toList())
                        }
                        "getStatus" -> {
                            val map = AudioStreamService.statusMap().toMutableMap()
                            val running = map["running"] == true
                            map["startOnBoot"] = Prefs.startOnBoot(this)
                            map["runInBackground"] = Prefs.runInBackground(this)
                            map["sessionActive"] = Prefs.sessionActive(this)
                            // Khi service đang chạy: lấy trạng thái kênh từ service, không ghi đè Prefs cũ
                            if (!running) {
                                map["enableSpeaker"] = Prefs.enableSpeaker(this)
                                map["enableMic"] = Prefs.enableMic(this)
                                map["enableCamera"] = Prefs.enableCamera(this)
                            }
                            map["cameraFront"] = Prefs.cameraFront(this)
                            map["cameraRotation"] = Prefs.cameraRotation(this)
                            map["pairCode"] = Prefs.pairCode(this)
                            map["paired"] = SoundsCrypto.hasKey() || Prefs.pairCode(this).isNotBlank()
                            map["transportMode"] = Prefs.transportMode(this)
                            map["audioOutput"] = Prefs.audioOutput(this)
                            map["audioOutputs"] = Prefs.audioOutputs(this).toList()
                            result.success(map)
                        }
                        "setTransportMode" -> {
                            val mode = call.argument<String>("mode") ?: Prefs.TRANSPORT_WIFI
                            Prefs.setTransportMode(this, mode)
                            val saved = Prefs.transportMode(this)
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_UPDATE_TRANSPORT
                                putExtra(AudioStreamService.EXTRA_TRANSPORT_MODE, saved)
                            }
                            startService(intent)
                            Log.i(TAG, "setTransportMode=$saved")
                            result.success(saved)
                        }
                        "getTransportMode" -> result.success(Prefs.transportMode(this))
                        "openUsbTetherSettings" -> {
                            openUsbTetherSettings()
                            result.success(null)
                        }
                        "saveSessionChannels" -> {
                            val speaker = call.argument<Boolean>("enableSpeaker") ?: Prefs.enableSpeaker(this)
                            val mic = call.argument<Boolean>("enableMic") ?: Prefs.enableMic(this)
                            val camera = call.argument<Boolean>("enableCamera") ?: Prefs.enableCamera(this)
                            Prefs.setEnableSpeaker(this, speaker)
                            Prefs.setEnableMic(this, mic)
                            Prefs.setEnableCamera(this, camera)
                            Log.i(TAG, "saveSessionChannels speaker=$speaker mic=$mic camera=$camera")
                            result.success(null)
                        }
                        "setStartOnBoot" -> {
                            val enabled = call.argument<Boolean>("enabled") ?: true
                            Prefs.setStartOnBoot(this, enabled)
                            result.success(null)
                        }
                        "getStartOnBoot" -> result.success(Prefs.startOnBoot(this))
                        "requestBatteryOptimization" -> {
                            requestIgnoreBatteryOptimizations()
                            result.success(null)
                        }
                        "setCameraFacing" -> {
                            val front = call.argument<Boolean>("front") ?: true
                            Prefs.setCameraFront(this, front)
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_CAMERA_CONTROL
                                putExtra(
                                    AudioStreamService.EXTRA_CAMERA_FACING,
                                    if (front) "front" else "back"
                                )
                            }
                            startService(intent)
                            result.success(null)
                        }
                        "toggleCameraFacing" -> {
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_CAMERA_CONTROL
                                putExtra(AudioStreamService.EXTRA_CAMERA_FACING, "toggle")
                            }
                            startService(intent)
                            result.success(null)
                        }
                        "rotateCamera" -> {
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_CAMERA_CONTROL
                                putExtra(AudioStreamService.EXTRA_CAMERA_ROTATE_CW, true)
                            }
                            startService(intent)
                            result.success(null)
                        }
                        "setCameraRotation" -> {
                            val degrees = call.argument<Int>("degrees") ?: 0
                            Prefs.setCameraRotation(this, degrees)
                            val intent = Intent(this, AudioStreamService::class.java).apply {
                                action = AudioStreamService.ACTION_CAMERA_CONTROL
                                putExtra(AudioStreamService.EXTRA_CAMERA_ROTATION, degrees)
                            }
                            startService(intent)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "MethodChannel ${call.method} lỗi", e)
                    result.error("SOUNDS_ERROR", e.message, null)
                }
            }
    }

    private fun startMediaService(
        name: String,
        speaker: Boolean,
        mic: Boolean,
        camera: Boolean,
        pairCode: String
    ) {
        val intent = Intent(this, AudioStreamService::class.java).apply {
            putExtra(AudioStreamService.EXTRA_DEVICE_NAME, name)
            putExtra(AudioStreamService.EXTRA_ENABLE_SPEAKER, speaker)
            putExtra(AudioStreamService.EXTRA_ENABLE_MIC, mic)
            putExtra(AudioStreamService.EXTRA_ENABLE_CAMERA, camera)
            putExtra(AudioStreamService.EXTRA_PAIR_CODE, pairCode)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun ensureRuntimePermissions(mic: Boolean, camera: Boolean) {
        val need = mutableListOf<String>()
        if (mic && ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED
        ) {
            need.add(Manifest.permission.RECORD_AUDIO)
        }
        if (camera && ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
            != PackageManager.PERMISSION_GRANTED
        ) {
            need.add(Manifest.permission.CAMERA)
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            need.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (need.isNotEmpty()) {
            ActivityCompat.requestPermissions(this, need.toTypedArray(), 1001)
        }
    }

    private fun requestIgnoreBatteryOptimizations() {
        try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
            val pm = getSystemService(POWER_SERVICE) as PowerManager
            if (pm.isIgnoringBatteryOptimizations(packageName)) return
            startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:$packageName")
                }
            )
        } catch (e: Exception) {
            Log.e(TAG, "requestIgnoreBatteryOptimizations lỗi", e)
        }
    }

    private fun openUsbTetherSettings() {
        val candidates = listOf(
            Intent("android.settings.TETHER_SETTINGS"),
            Intent(Settings.ACTION_WIRELESS_SETTINGS),
            Intent(Settings.ACTION_SETTINGS)
        )
        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                Log.i(TAG, "Mở cài đặt tether: ${intent.action}")
                return
            } catch (e: Exception) {
                Log.e(TAG, "Không mở được ${intent.action}", e)
            }
        }
    }

    override fun onDestroy() {
        speakerRouter?.stopWatching()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "com.sounds.mobile/audio"
        private const val TAG = "MainActivity"
    }
}
