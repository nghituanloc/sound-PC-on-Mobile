package com.sounds.sounds_mobile

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.SystemClock
import android.util.Log

/**
 * Ép phát ra loa ngoài dù có tai nghe / Bluetooth.
 * Có debounce để không làm gián đoạn AudioTrack khi gọi liên tục.
 */
class SpeakerRouter(private val context: Context) {
    private val audioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    @Volatile
    private var micActive = false

    @Volatile
    private var lastForceAt = 0L

    private val deviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
            forceSpeaker(micActive, force = true)
        }

        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
            forceSpeaker(micActive, force = true)
        }
    }

    fun startWatching() {
        try {
            audioManager.registerAudioDeviceCallback(deviceCallback, null)
            forceSpeaker(micActive, force = true)
        } catch (e: Exception) {
            Log.e(TAG, "startWatching lỗi", e)
        }
    }

    fun stopWatching() {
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
        } catch (e: Exception) {
            Log.e(TAG, "reset audio mode lỗi", e)
        }
    }

    fun forceSpeaker(micActive: Boolean = this.micActive, force: Boolean = false) {
        val micChanged = this.micActive != micActive
        this.micActive = micActive
        val now = SystemClock.elapsedRealtime()
        if (!force && !micChanged && now - lastForceAt < DEBOUNCE_MS) {
            return
        }
        lastForceAt = now

        try {
            @Suppress("DEPRECATION")
            audioManager.isSpeakerphoneOn = true

            val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            val builtin = devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
            if (builtin == null) {
                Log.w(TAG, "Không tìm thấy loa ngoài tích hợp")
                return
            }

            if (micActive) {
                audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    audioManager.setCommunicationDevice(builtin)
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
            Log.e(TAG, "forceSpeaker lỗi", e)
        }
    }

    fun preferredSpeakerDevice(): AudioDeviceInfo? {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
    }

    companion object {
        private const val TAG = "SpeakerRouter"
        private const val DEBOUNCE_MS = 2500L
    }
}
