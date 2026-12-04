package com.sounds.sounds_mobile

import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Giải mã Opus frame thô → PCM16 bằng MediaCodec (low latency).
 */
class OpusDecoder(
    private val sampleRate: Int = 48000,
    private val channels: Int = 2
) : AutoCloseable {
    private var codec: MediaCodec? = null
    private var inputEos = false

    fun start(): Boolean {
        return try {
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, sampleRate, channels)
            // Opus Identification Header (RFC 7845)
            format.setByteBuffer("csd-0", ByteBuffer.wrap(buildOpusHead()))
            // Pre-skip info sometimes required as csd-1 / csd-2 on some devices
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4000)

            val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
            c.configure(format, null, null, 0)
            c.start()
            codec = c
            Log.i(TAG, "MediaCodec Opus decoder sẵn sàng")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Không tạo được Opus decoder, sẽ dùng PCM nếu có", e)
            codec = null
            false
        }
    }

    /**
     * @return PCM16 interleaved, hoặc null nếu chưa có output
     */
    fun decode(opusFrame: ByteArray): ByteArray? {
        val c = codec ?: return null
        try {
            val inIndex = c.dequeueInputBuffer(2_000)
            if (inIndex >= 0) {
                val inBuf = c.getInputBuffer(inIndex) ?: return null
                inBuf.clear()
                inBuf.put(opusFrame)
                c.queueInputBuffer(inIndex, 0, opusFrame.size, System.nanoTime() / 1000, 0)
            }

            val info = MediaCodec.BufferInfo()
            val outIndex = c.dequeueOutputBuffer(info, 2_000)
            if (outIndex >= 0) {
                val outBuf = c.getOutputBuffer(outIndex)
                if (outBuf == null || info.size <= 0) {
                    c.releaseOutputBuffer(outIndex, false)
                    return null
                }
                val pcm = ByteArray(info.size)
                outBuf.position(info.offset)
                outBuf.get(pcm, 0, info.size)
                c.releaseOutputBuffer(outIndex, false)
                return pcm
            }
            if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                Log.d(TAG, "Opus output format: ${c.outputFormat}")
            }
        } catch (e: Exception) {
            Log.e(TAG, "decode Opus lỗi", e)
        }
        return null
    }

    override fun close() {
        try {
            codec?.stop()
            codec?.release()
        } catch (e: Exception) {
            Log.e(TAG, "close Opus decoder lỗi", e)
        }
        codec = null
    }

    private fun buildOpusHead(): ByteArray {
        // https://datatracker.ietf.org/doc/html/rfc7845#section-5.1
        val buf = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("OpusHead".toByteArray(Charsets.US_ASCII))
        buf.put(1) // version
        buf.put(channels.toByte())
        buf.putShort(312.toShort()) // pre-skip typical
        buf.putInt(sampleRate)
        buf.putShort(0) // output gain
        buf.put(0) // channel mapping family
        return buf.array()
    }

    companion object {
        private const val TAG = "OpusDecoder"
    }
}
