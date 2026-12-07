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
 * Định tuyến phát PC → một hoặc nhiều thiết bị ra trên điện thoại.
 * Không còn chế độ "Hệ thống"; chọn Loa máy / BT / tai nghe / USB (multiselect).
 */
class SpeakerRouter(private val context: Context) {
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    @Volatile
    private var micActive = false

    @Volatile
    private var lastForceAt = 0L

    @Volatile
    private var trackedTracks: List<AudioTrack> = emptyList()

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
        trackedTracks = if (track == null) emptyList() else listOf(track)
        applyRouting(micActive = micActive, force = true)
    }

    fun attachTracks(tracks: List<AudioTrack>) {
        trackedTracks = tracks.toList()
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
        trackedTracks = emptyList()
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

        val selected = Prefs.audioOutputs(context)
        try {
            val resolved = resolveDevices(selected)
            val tracks = trackedTracks
            if (tracks.isNotEmpty() && resolved.isNotEmpty()) {
                val n = minOf(tracks.size, resolved.size)
                for (i in 0 until n) {
                    val track = tracks[i]
                    val device = resolved[i].second
                    try {
                        val ok = track.setPreferredDevice(device)
                        Log.i(TAG, "Track[$i] → ${describe(device)} ok=$ok")
                    } catch (e: Exception) {
                        Log.e(TAG, "setPreferredDevice[$i] lỗi", e)
                    }
                }
            }

            val wantBuiltin = Prefs.AUDIO_OUT_BUILTIN in selected
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = wantBuiltin

            // Giữ MODE_NORMAL khi phát nhạc qua Speakers — MODE_IN_COMMUNICATION
            // bật AGC/NS của hệ thống dễ làm tiếng rè/méo trên loa máy.
            // Chỉ dùng IN_COMMUNICATION khi mic bật và không phát loa (đàm thoại thuần).
            val wantComm = micActive && !wantBuiltin
            if (wantComm) {
                audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    val comm = resolved.firstOrNull()?.second
                    try {
                        if (comm != null) audioManager.setCommunicationDevice(comm)
                        else audioManager.clearCommunicationDevice()
                    } catch (e: Exception) {
                        Log.e(TAG, "communicationDevice lỗi", e)
                    }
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
        } catch (e: Exception) {
            Log.e(TAG, "applyRouting lỗi selected=$selected", e)
        }
    }

    fun preferredSpeakerDevice(): AudioDeviceInfo? =
        resolveDevices(Prefs.audioOutputs(context)).firstOrNull()?.second

    /** Danh sách chip: Loa máy + thiết bị đang kết nối (không có Hệ thống). */
    fun listOutputs(): List<Map<String, Any?>> {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val selected = Prefs.audioOutputs(context)
        val out = mutableListOf<Map<String, Any?>>()

        out += mapOf(
            "id" to Prefs.AUDIO_OUT_BUILTIN,
            "label" to "Loa máy",
            "selected" to (Prefs.AUDIO_OUT_BUILTIN in selected),
            "available" to devices.any { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
        )

        val seen = mutableSetOf(Prefs.AUDIO_OUT_BUILTIN)
        for (d in devices) {
            val id = categoryOf(d) ?: continue
            if (!seen.add(id)) continue
            out += mapOf(
                "id" to id,
                "label" to labelOf(d, id),
                "selected" to (id in selected),
                "available" to true
            )
        }

        for (id in selected) {
            if (id in seen) continue
            out += mapOf(
                "id" to id,
                "label" to fallbackLabel(id),
                "selected" to true,
                "available" to false
            )
        }
        return out
    }

    /** Thiết bị theo thứ tự: loa máy trước, rồi các loại khác đã chọn còn cắm. */
    fun resolveDevices(ids: Set<String> = Prefs.audioOutputs(context)): List<Pair<String, AudioDeviceInfo>> {
        val ordered = LinkedHashSet<String>()
        if (Prefs.AUDIO_OUT_BUILTIN in ids) ordered.add(Prefs.AUDIO_OUT_BUILTIN)
        ids.filterTo(ordered) { it != Prefs.AUDIO_OUT_BUILTIN }

        val result = mutableListOf<Pair<String, AudioDeviceInfo>>()
        for (id in ordered) {
            val device = resolveOne(id) ?: continue
            result += id to device
        }
        if (result.isEmpty()) {
            resolveOne(Prefs.AUDIO_OUT_BUILTIN)?.let {
                result += Prefs.AUDIO_OUT_BUILTIN to it
            }
        }
        return result
    }

    private fun resolveOne(mode: String): AudioDeviceInfo? {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return when (mode) {
            Prefs.AUDIO_OUT_BUILTIN ->
                devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            Prefs.AUDIO_OUT_WIRED ->
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                        it.type == AudioDeviceInfo.TYPE_USB_HEADSET
                }
            Prefs.AUDIO_OUT_BLUETOOTH ->
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
                }
            Prefs.AUDIO_OUT_USB ->
                devices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_USB_DEVICE ||
                        it.type == AudioDeviceInfo.TYPE_USB_HEADSET ||
                        it.type == AudioDeviceInfo.TYPE_USB_ACCESSORY
                }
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
