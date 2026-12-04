package com.sounds.sounds_mobile

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Process
import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.math.abs

/**
 * Gửi mic PCM mono 48k lên Host.
 * Khi loa PC đang phát trên cùng máy: bật AEC + duck theo mức loa để giảm vọng chồng.
 */
class MicSender {
    private val running = AtomicBoolean(false)
    private var thread: Thread? = null
    private var record: AudioRecord? = null
    private var socket: DatagramSocket? = null
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var agc: AutomaticGainControl? = null
    private val host = AtomicReference<InetAddress?>(null)
    private val frames = AtomicLong(0)
    private val echoCancel = AtomicBoolean(false)
    private val speakerLevel = AtomicReference<(() -> Float)?>(null)
    private val sessionGen = AtomicInteger(0)
    private var seq = 0

    fun setHost(address: InetAddress?) {
        host.set(address)
    }

    fun framesSent(): Long = frames.get()

    /** Cấu hình chống vọng; đổi khi đang chạy sẽ restart mic. */
    fun setEchoCancel(enabled: Boolean, levelProvider: (() -> Float)? = null) {
        speakerLevel.set(levelProvider)
        val prev = echoCancel.getAndSet(enabled)
        if (prev != enabled && running.get()) {
            Log.i(TAG, "Đổi echoCancel $prev → $enabled, restart mic")
            stop()
            start()
        }
    }

    fun start() {
        if (!running.compareAndSet(false, true)) return
        frames.set(0)
        seq = 0
        val mySession = sessionGen.incrementAndGet()
        thread = thread(name = "sounds-mic", start = true) { loop(mySession) }
        Log.i(TAG, "MicSender start echoCancel=${echoCancel.get()} session=$mySession")
    }

    fun stop() {
        sessionGen.incrementAndGet()
        running.set(false)
        releaseEffects()
        try {
            record?.stop()
        } catch (_: Exception) {
        }
        try {
            record?.release()
        } catch (_: Exception) {
        }
        record = null
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
        thread = null
        Log.i(TAG, "MicSender stop")
    }

    private fun loop(mySession: Int) {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val bufSize = minBuf.coerceAtLeast(PCM_FRAME * 4)
        val wantEcho = echoCancel.get()
        try {
            // Luôn MIC: VOICE_COMMUNICATION dễ làm mất tiếng khi vừa phát loa media
            record = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bufSize
            )
            if (record?.state != AudioRecord.STATE_INITIALIZED) {
                Log.e(TAG, "AudioRecord MIC lỗi, thử UNPROCESSED/DEFAULT")
                record?.release()
                val fallback = if (android.os.Build.VERSION.SDK_INT >= 24) {
                    MediaRecorder.AudioSource.UNPROCESSED
                } else {
                    MediaRecorder.AudioSource.DEFAULT
                }
                record = AudioRecord(
                    fallback,
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    bufSize
                )
            }
            if (record?.state != AudioRecord.STATE_INITIALIZED) {
                Log.e(TAG, "AudioRecord không khởi tạo được")
                if (sessionGen.get() == mySession) running.set(false)
                return
            }
            if (sessionGen.get() != mySession) {
                record?.release()
                record = null
                return
            }
            enableEffects(record!!.audioSessionId, wantEcho)
            socket = DatagramSocket()
            record?.startRecording()
        } catch (e: Exception) {
            Log.e(TAG, "Mic start lỗi", e)
            releaseEffects()
            if (sessionGen.get() == mySession) running.set(false)
            return
        }

        val pcm = ByteArray(PCM_FRAME)
        val packetBuf = ByteArray(HEADER + PCM_FRAME)

        while (running.get() && sessionGen.get() == mySession) {
            try {
                val read = record?.read(pcm, 0, pcm.size) ?: -1
                if (read <= 0) {
                    Thread.sleep(2)
                    continue
                }
                val target = host.get() ?: continue

                if (echoCancel.get()) {
                    applyEchoDuck(pcm, read)
                }

                putIntLE(packetBuf, 0, MAGIC)
                packetBuf[4] = TYPE_MIC.toByte()
                packetBuf[5] = VERSION.toByte()
                packetBuf[6] = FLAG_PCM.toByte()
                packetBuf[7] = 0
                putIntLE(packetBuf, 8, seq++)
                putIntLE(packetBuf, 12, System.currentTimeMillis().toInt())
                putShortLE(packetBuf, 16, 1) // mono
                putShortLE(packetBuf, 18, (SAMPLE_RATE / 100).toShort())
                putShortLE(packetBuf, 20, read.toShort())
                System.arraycopy(pcm, 0, packetBuf, HEADER, read)

                val packet = DatagramPacket(packetBuf, HEADER + read, target, MIC_PORT)
                socket?.send(packet)
                frames.incrementAndGet()
            } catch (e: Exception) {
                if (running.get()) {
                    Log.e(TAG, "Mic loop lỗi", e)
                    try {
                        Thread.sleep(20)
                    } catch (_: InterruptedException) {
                    }
                }
            }
        }
        // Chỉ dọn tài nguyên của session này
        if (sessionGen.get() != mySession) return
        releaseEffects()
        try {
            record?.stop()
        } catch (_: Exception) {
        }
        try {
            record?.release()
        } catch (_: Exception) {
        }
        record = null
    }

    /** Hạ nhẹ mic khi loa đang phát — tránh cắt gần im (trước đây duck quá mạnh). */
    private fun applyEchoDuck(pcm: ByteArray, length: Int) {
        val spk = (speakerLevel.get()?.invoke() ?: 0f).coerceIn(0f, 1f)
        if (spk < 0.12f) return
        // Chỉ hạ tối đa ~40% khi loa to
        val gain = (1f - (spk - 0.12f) * 0.45f).coerceIn(0.55f, 1f)
        if (abs(gain - 1f) < 0.02f) return
        val samples = length / 2
        for (i in 0 until samples) {
            val o = i * 2
            val s = ((pcm[o].toInt() and 0xff) or (pcm[o + 1].toInt() shl 8)).toShort()
            val v = (s * gain).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            pcm[o] = (v and 0xff).toByte()
            pcm[o + 1] = ((v shr 8) and 0xff).toByte()
        }
    }

    private fun enableEffects(sessionId: Int, wantEcho: Boolean) {
        releaseEffects()
        if (!wantEcho) return
        try {
            if (AcousticEchoCanceler.isAvailable()) {
                aec = AcousticEchoCanceler.create(sessionId)?.also {
                    it.enabled = true
                    Log.i(TAG, "AEC bật session=$sessionId")
                }
            } else {
                Log.w(TAG, "Thiết bị không hỗ trợ AEC")
            }
        } catch (e: Exception) {
            Log.e(TAG, "AEC lỗi", e)
        }
        try {
            if (NoiseSuppressor.isAvailable()) {
                ns = NoiseSuppressor.create(sessionId)?.also {
                    it.enabled = true
                    Log.i(TAG, "NoiseSuppressor bật")
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "NS lỗi", e)
        }
        try {
            if (AutomaticGainControl.isAvailable()) {
                agc = AutomaticGainControl.create(sessionId)?.also {
                    it.enabled = true
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "AGC lỗi", e)
        }
    }

    private fun releaseEffects() {
        try {
            aec?.release()
        } catch (_: Exception) {
        }
        aec = null
        try {
            ns?.release()
        } catch (_: Exception) {
        }
        ns = null
        try {
            agc?.release()
        } catch (_: Exception) {
        }
        agc = null
    }

    companion object {
        private const val TAG = "MicSender"
        private const val MAGIC = 0x534E4453
        private const val VERSION = 3
        private const val TYPE_MIC = 11
        private const val FLAG_PCM = 1
        private const val SAMPLE_RATE = 48000
        private const val FRAME_MS = 10
        private const val PCM_FRAME = SAMPLE_RATE * FRAME_MS / 1000 * 2
        private const val HEADER = 22
        private const val MIC_PORT = 51203

        private fun putIntLE(buf: ByteArray, offset: Int, value: Int) {
            ByteBuffer.wrap(buf, offset, 4).order(ByteOrder.LITTLE_ENDIAN).putInt(value)
        }

        private fun putShortLE(buf: ByteArray, offset: Int, value: Short) {
            ByteBuffer.wrap(buf, offset, 2).order(ByteOrder.LITTLE_ENDIAN).putShort(value)
        }
    }
}
