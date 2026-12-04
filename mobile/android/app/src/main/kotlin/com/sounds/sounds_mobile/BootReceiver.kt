package com.sounds.sounds_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_LOCKED_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }

        if (!Prefs.startOnBoot(context)) {
            Log.i(TAG, "Bỏ qua boot: startOnBoot=false")
            return
        }
        if (!Prefs.sessionActive(context)) {
            Log.i(TAG, "Bỏ qua boot: session chưa active (chưa Bắt đầu lần trước)")
            return
        }
        val pairCode = Prefs.pairCode(context)
        if (pairCode.isBlank()) {
            Log.i(TAG, "Bỏ qua boot: chưa có mã ghép cặp")
            return
        }

        try {
            val service = Intent(context, AudioStreamService::class.java).apply {
                putExtra(AudioStreamService.EXTRA_DEVICE_NAME, Prefs.deviceName(context))
                putExtra(AudioStreamService.EXTRA_ENABLE_SPEAKER, Prefs.enableSpeaker(context))
                putExtra(AudioStreamService.EXTRA_ENABLE_MIC, Prefs.enableMic(context))
                putExtra(AudioStreamService.EXTRA_ENABLE_CAMERA, Prefs.enableCamera(context))
                putExtra(AudioStreamService.EXTRA_PAIR_CODE, pairCode)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(service)
            } else {
                context.startService(service)
            }
            Log.i(TAG, "Đã khởi động Sounds sau boot")
        } catch (e: Exception) {
            Log.e(TAG, "Khởi động sau boot lỗi", e)
        }
    }

    companion object {
        private const val TAG = "BootReceiver"
    }
}
