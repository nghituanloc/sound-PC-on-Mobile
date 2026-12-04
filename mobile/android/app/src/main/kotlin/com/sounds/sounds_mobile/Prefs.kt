package com.sounds.sounds_mobile

import android.content.Context

object Prefs {
    private const val NAME = "sounds_prefs"
    private const val KEY_BOOT = "start_on_boot"
    private const val KEY_BG = "run_in_background"
    private const val KEY_DEVICE = "device_name"
    private const val KEY_SPEAKER = "enable_speaker"
    private const val KEY_MIC = "enable_mic"
    private const val KEY_CAMERA = "enable_camera"
    private const val KEY_CAM_FRONT = "camera_front"
    private const val KEY_CAM_ROT = "camera_rotation"
    private const val KEY_PAIR_CODE = "pair_code"
    private const val KEY_SESSION = "session_active"
    private const val KEY_TRANSPORT = "transport_mode"
    private const val KEY_AUDIO_OUT = "audio_output"

    const val TRANSPORT_WIFI = "wifi"
    const val TRANSPORT_USB = "usb"

    /** Loa ngoài điện thoại (luôn có trong danh sách chọn). */
    const val AUDIO_OUT_BUILTIN = "builtin"
    const val AUDIO_OUT_WIRED = "wired"
    const val AUDIO_OUT_BLUETOOTH = "bluetooth"
    const val AUDIO_OUT_USB = "usb"

    private fun sp(context: Context) =
        context.getSharedPreferences(NAME, Context.MODE_PRIVATE)

    fun startOnBoot(context: Context): Boolean =
        sp(context).getBoolean(KEY_BOOT, true)

    fun setStartOnBoot(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_BOOT, value).apply()
    }

    fun runInBackground(context: Context): Boolean =
        sp(context).getBoolean(KEY_BG, true)

    fun setRunInBackground(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_BG, value).apply()
    }

    fun deviceName(context: Context): String =
        sp(context).getString(KEY_DEVICE, "Android") ?: "Android"

    fun setDeviceName(context: Context, value: String) {
        sp(context).edit().putString(KEY_DEVICE, value).apply()
    }

    fun enableSpeaker(context: Context): Boolean =
        sp(context).getBoolean(KEY_SPEAKER, true)

    fun setEnableSpeaker(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_SPEAKER, value).apply()
    }

    fun enableMic(context: Context): Boolean =
        sp(context).getBoolean(KEY_MIC, false)

    fun setEnableMic(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_MIC, value).apply()
    }

    fun enableCamera(context: Context): Boolean =
        sp(context).getBoolean(KEY_CAMERA, false)

    fun setEnableCamera(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_CAMERA, value).apply()
    }

    fun cameraFront(context: Context): Boolean =
        sp(context).getBoolean(KEY_CAM_FRONT, true)

    fun setCameraFront(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_CAM_FRONT, value).apply()
    }

    fun cameraRotation(context: Context): Int =
        sp(context).getInt(KEY_CAM_ROT, 90)

    fun setCameraRotation(context: Context, value: Int) {
        sp(context).edit().putInt(KEY_CAM_ROT, value).apply()
    }

    fun pairCode(context: Context): String =
        sp(context).getString(KEY_PAIR_CODE, "") ?: ""

    fun setPairCode(context: Context, value: String) {
        sp(context).edit().putString(KEY_PAIR_CODE, SoundsCrypto.normalizeCode(value)).apply()
    }

    /** true khi người dùng đã Bắt đầu và chưa Dừng — dùng để tự nối lại sau reboot/mở app. */
    fun sessionActive(context: Context): Boolean =
        sp(context).getBoolean(KEY_SESSION, false)

    fun setSessionActive(context: Context, value: Boolean) {
        sp(context).edit().putBoolean(KEY_SESSION, value).apply()
    }

    fun transportMode(context: Context): String {
        val v = sp(context).getString(KEY_TRANSPORT, TRANSPORT_WIFI) ?: TRANSPORT_WIFI
        return if (v == TRANSPORT_USB) TRANSPORT_USB else TRANSPORT_WIFI
    }

    fun setTransportMode(context: Context, value: String) {
        val mode = if (value == TRANSPORT_USB) TRANSPORT_USB else TRANSPORT_WIFI
        sp(context).edit().putString(KEY_TRANSPORT, mode).apply()
    }

    fun isUsbTransport(context: Context): Boolean =
        transportMode(context) == TRANSPORT_USB

    /** Một id (tương thích cũ) — phần tử đầu của tập đã chọn. */
    fun audioOutput(context: Context): String =
        audioOutputs(context).firstOrNull() ?: AUDIO_OUT_BUILTIN

    /** Tập thiết bị phát đồng thời (CSV trong prefs). */
    fun audioOutputs(context: Context): Set<String> {
        val raw = sp(context).getString(KEY_AUDIO_OUT, AUDIO_OUT_BUILTIN) ?: AUDIO_OUT_BUILTIN
        val parsed = raw.split(',')
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .map { normalizeAudioOutput(it) }
            .filter { it != "system" }
            .toMutableSet()
        if (parsed.isEmpty()) parsed.add(AUDIO_OUT_BUILTIN)
        return parsed
    }

    fun setAudioOutputs(context: Context, values: Collection<String>) {
        val set = values.map { normalizeAudioOutput(it) }
            .filter { it != "system" }
            .toMutableSet()
        if (set.isEmpty()) set.add(AUDIO_OUT_BUILTIN)
        // builtin trước cho dễ đọc
        val ordered = LinkedHashSet<String>()
        if (AUDIO_OUT_BUILTIN in set) ordered.add(AUDIO_OUT_BUILTIN)
        set.filterTo(ordered) { it != AUDIO_OUT_BUILTIN }
        sp(context).edit().putString(KEY_AUDIO_OUT, ordered.joinToString(",")).apply()
    }

    /** Bật/tắt một thiết bị trong tập chọn (không cho bỏ hết). */
    fun toggleAudioOutput(context: Context, id: String): Set<String> {
        val set = audioOutputs(context).toMutableSet()
        val key = normalizeAudioOutput(id)
        if (key in set) {
            if (set.size > 1) set.remove(key)
        } else {
            set.add(key)
        }
        setAudioOutputs(context, set)
        return audioOutputs(context)
    }

    fun setAudioOutput(context: Context, value: String) {
        // API cũ: chọn một thiết bị duy nhất
        setAudioOutputs(context, listOf(normalizeAudioOutput(value)))
    }

    fun normalizeAudioOutput(value: String): String = when (value) {
        AUDIO_OUT_WIRED,
        AUDIO_OUT_BLUETOOTH,
        AUDIO_OUT_USB -> value
        else -> AUDIO_OUT_BUILTIN
    }
}
