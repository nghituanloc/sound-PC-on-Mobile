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

    const val TRANSPORT_WIFI = "wifi"
    const val TRANSPORT_USB = "usb"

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
}
