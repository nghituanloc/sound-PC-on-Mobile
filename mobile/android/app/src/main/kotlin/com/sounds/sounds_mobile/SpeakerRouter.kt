package com.sounds.sounds_mobile

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.SystemClock
import android.util.Log

/**
 * Định tuyến phát PC → thiết bị ra trên điện thoại.
 * Mặc định luôn loa ngoài tích hợp dù có tai nghe / Bluetooth.
 */
class SpeakerRouter(private val context: Context) {
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    @Volatile
    private var micActive = false

    @Volatile
    private var lastForceAt = 0L

    @Volatile
    private var trackedTrack: AudioTrack? = null

    @Volatile
    private var onDevicesChanged: (() -> Unit)? = null

    private val deviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
            applyRouting(micActive = micActive, force = true)
            onDevicesChanged?.invoke()
        }

        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
            applyRouting(micActive = micActive, force = true)
            onDevicesChanged?.invoke()
        }
    }

    fun setOnDevicesChanged(listener: (() -> Unit)?) {
        onDevicesChanged = listener
    }

    fun attachTrack(track: AudioTrack?) {
        trackedTrack = track
        applyRouting(micActive = micActive, force = true)
    }

    fun startWatching() {
        try {
            audioManager.registerAudioDeviceCallback(deviceCallback, null)
            applyRouting(micActive = micActive, force = true)
        } catch (e: Exception) {
            Log.e(TAG, "startWatching lỗi", e)
        }
    }

    fun stopWatching() {
        trackedTrack = null
        onDevicesChanged = null
        try {
            audioManager.unregisterAudioDeviceCallback(deviceCallback)
        } catch (e: Exception) {
            Log.e(TAG, "stopWatching lỗi", e)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audioManager.clearCommunicationDevice()
            }
            audioManager.mode = AudioManager.MODE_NORMAL
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = false
        } catch (e: Exception) {
            Log.e(TAG, "reset audio mode lỗi", e)
        }
    }

    /** Tương thích API cũ. */
    fun forceSpeaker(micActive: Boolean = this.micActive, force: Boolean = false) {
        applyRouting(micActive = micActive, force = force)
    }

    fun applyRouting(micActive: Boolean = this.micActive, force: Boolean = false) {
        val micChanged = this.micActive != micActive
        this.micActive = micActive
        val now = SystemClock.elapsedRealtime()
        if (!force && !micChanged && now - lastForceAt < DEBOUNCE_MS) {
            return
        }
        lastForceAt = now

        val mode = Prefs.audioOutput(context)
        try {
            val target = resolveDevice(mode)
            val track = trackedTrack
            if (track != null) {
                try {
                    val ok = track.setPreferredDevice(target)
                    Log.i(
                        TAG,
                        "AudioTrack preferredDevice mode=$mode target=${describe(target)} ok=$ok"
                    )
                } catch (e: Exception) {
                    Log.e(TAG, "setPreferredDevice lỗi", e)
                }
            }

            when (mode) {
                Prefs.AUDIO_OUT_BUILTIN -> {
                    @Suppress("DEPRECATION")
                    audioManager.isSpeakerphoneOn = true
                    if (micActive) {
                        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && target != null) {
                            audioManager.setCommunicationDevice(target)
                        }
                    } else {
                        audioManager.mode = AudioManager.MODE_NORMAL
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            try {
                                audioManager.clearCommunicationDevice()
                            } catch (_: Exception) {
                            }
                        }
                    }
                }
                else -> {
                    @Suppress("DEPRECATION")
                    audioManager.isSpeakerphoneOn = false
                    audioManager.mode =
                        if (micActive) AudioManager.MODE_IN_COMMUNICATION else AudioManager.MODE_NORMAL
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        try {
                            if (micActive && target != null) {
                                audioManager.setCommunicationDevice(target)
                            } else {
                                audioManager.clearCommunicationDevice()
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "communicationDevice lỗi", e)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "applyRouting lỗi mode=$mode", e)
        }
    }

    fun preferredSpeakerDevice(): AudioDeviceInfo? =
        resolveDevice(Prefs.audioOutput(context))

    fun listOutputs(): List<Map<String, Any?>> {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val selected = Prefs.audioOutput(context)
        val out = mutableListOf<Map<String, Any?>>()

        out += mapOf(
            "id" to Prefs.AUDIO_OUT_BUILTIN,
            "label" to "Loa máy",
            "selected" to (selected == Prefs.AUDIO_OUT_BUILTIN),
            "available" to devices.any { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
        )
        out += mapOf(
            "id" to Prefs.AUDIO_OUT_SYSTEM,
            "label" to "Hệ thống",
            "selected" to (selected == Prefs.AUDIO_OUT_SYSTEM),
            "available" to true
        )

        val seen = mutableSetOf(Prefs.AUDIO_OUT_BUILTIN, Prefs.AUDIO_OUT_SYSTEM)
        for (d in devices) {
            val id = categoryOf(d) ?: continue
            if (!seen.add(id)) continue
            out += mapOf(
                "id" to id,
                "label" to labelOf(d, id),
                "selected" to (selected == id),
                "available" to true
            )
        }

        // Nếu đã chọn loại đang mất kết nối, vẫn hiện để người dùng biết.
        if (selected !in seen && selected != Prefs.AUDIO_OUT_BUILTIN && selected != Prefs.AUDIO_OUT_SYSTEM) {
            out += mapOf(
                "id" to selected,
                "label" to fallbackLabel(selected),
                "selected" to true,
                "available" to false
            )
        }
        return out
    }

    private fun resolveDevice(mode: String): AudioDeviceInfo? {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return when (mode) {
            Prefs.AUDIO_OUT_SYSTEM -> null
            Prefs.AUDIO_OUT_BUILTIN ->
                devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            Prefs.AUDIO_OUT_WIRED ->
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                        it.type == AudioDeviceInfo.TYPE_USB_HEADSET
                } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            Prefs.AUDIO_OUT_BLUETOOTH ->
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
                } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            Prefs.AUDIO_OUT_USB ->
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_USB_DEVICE ||
                        it.type == AudioDeviceInfo.TYPE_USB_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_USB_ACCESSORY
                } ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            else ->
                devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
        }
    }

    private fun categoryOf(d: AudioDeviceInfo): String? = when (d.type) {
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> Prefs.AUDIO_OUT_WIRED
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> Prefs.AUDIO_OUT_BLUETOOTH
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_USB_ACCESSORY -> Prefs.AUDIO_OUT_USB
        else -> null
    }

    private fun labelOf(d: AudioDeviceInfo, id: String): String {
        val name = d.productName?.toString()?.trim().orEmpty()
        return when (id) {
            Prefs.AUDIO_OUT_WIRED -> if (name.isNotEmpty()) name else "Tai nghe dây"
            Prefs.AUDIO_OUT_BLUETOOTH -> if (name.isNotEmpty()) name else "Bluetooth"
            Prefs.AUDIO_OUT_USB -> if (name.isNotEmpty()) name else "USB audio"
            else -> name.ifEmpty { fallbackLabel(id) }
        }
    }

    private fun fallbackLabel(id: String): String = when (id) {
        Prefs.AUDIO_OUT_WIRED -> "Tai nghe dây"
        Prefs.AUDIO_OUT_BLUETOOTH -> "Bluetooth"
        Prefs.AUDIO_OUT_USB -> "USB audio"
        Prefs.AUDIO_OUT_SYSTEM -> "Hệ thống"
        else -> "Loa máy"
    }

    private fun describe(device: AudioDeviceInfo?): String {
        if (device == null) return "null"
        return "${device.productName}/${device.type}"
    }

    companion object {
        private const val TAG = "SpeakerRouter"
        private const val DEBOUNCE_MS = 800L
    }
}
