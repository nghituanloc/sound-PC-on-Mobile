package com.sounds.sounds_mobile

import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Ghép cặp + AES-GCM cho payload media (khớp SoundsCrypto.cs trên Host).
 */
object SoundsCrypto {
    private const val TAG = "SoundsCrypto"
    private const val AUTH_LEN = 8
    private const val NONCE_LEN = 12
    private const val TAG_LEN = 16

    @Volatile
    private var key: ByteArray? = null

    @Volatile
    private var keySpec: SecretKeySpec? = null

    private val secureRandom = SecureRandom()
    private val decryptCipher: ThreadLocal<Cipher> = ThreadLocal.withInitial {
        Cipher.getInstance("AES/GCM/NoPadding")
    }
    private val encryptCipher: ThreadLocal<Cipher> = ThreadLocal.withInitial {
        Cipher.getInstance("AES/GCM/NoPadding")
    }

    private var decryptFailLogBudget = 8

    fun hasKey(): Boolean = key != null

    fun clear() {
        key?.fill(0)
        key = null
        keySpec = null
    }

    fun normalizeCode(code: String): String =
        code.trim().uppercase().filter { it.isLetterOrDigit() }

    fun setPairCode(code: String) {
        val normalized = normalizeCode(code)
        if (normalized.length < 4) {
            Log.e(TAG, "Mã ghép cặp quá ngắn")
            clear()
            return
        }
        val k = deriveKey(normalized)
        key = k
        keySpec = SecretKeySpec(k, "AES")
        decryptFailLogBudget = 8
        Log.i(TAG, "Đã đặt mã ghép cặp (len=${normalized.length})")
    }

    fun deriveKey(pairCode: String): ByteArray {
        val material = ("SoundsPairV3|" + normalizeCode(pairCode)).toByteArray(Charsets.UTF_8)
        return MessageDigest.getInstance("SHA-256").digest(material)
    }

    /** Token cố định theo khóa ghép cặp (khớp SoundsCrypto.cs). */
    fun computeAuthToken(): ByteArray {
        val k = key ?: throw IllegalStateException("Chưa có mã ghép cặp")
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(k, "HmacSHA256"))
        val full = mac.doFinal("SNDS-PAIR-V3".toByteArray(Charsets.UTF_8))
        return full.copyOf(AUTH_LEN)
    }

    fun verifyAuthToken(token: ByteArray, offset: Int = 0): Boolean {
        if (key == null || token.size - offset < AUTH_LEN) return false
        val expected = computeAuthToken()
        var diff = 0
        for (i in 0 until AUTH_LEN) {
            diff = diff or ((expected[i].toInt() and 0xff) xor (token[offset + i].toInt() and 0xff))
        }
        return diff == 0
    }

    /** nonce(12) + cipher + tag(16) */
    fun encrypt(seq: Int, channelId: Int, plain: ByteArray): ByteArray {
        val spec = keySpec ?: throw IllegalStateException("Chưa có mã ghép cặp")
        val nonce = ByteArray(NONCE_LEN)
        ByteBuffer.wrap(nonce, 0, 4).order(ByteOrder.LITTLE_ENDIAN).putInt(seq)
        nonce[4] = (channelId and 0xff).toByte()
        val rnd = ByteArray(7)
        secureRandom.nextBytes(rnd)
        System.arraycopy(rnd, 0, nonce, 5, 7)

        val cipher = encryptCipher.get()
        cipher.init(Cipher.ENCRYPT_MODE, spec, GCMParameterSpec(TAG_LEN * 8, nonce))
        val cipherAndTag = cipher.doFinal(plain)
        val out = ByteArray(NONCE_LEN + cipherAndTag.size)
        System.arraycopy(nonce, 0, out, 0, NONCE_LEN)
        System.arraycopy(cipherAndTag, 0, out, NONCE_LEN, cipherAndTag.size)
        return out
    }

    fun decrypt(seq: Int, channelId: Int, payload: ByteArray): ByteArray? {
        val spec = keySpec
        if (spec == null) {
            if (decryptFailLogBudget > 0) {
                decryptFailLogBudget--
                Log.e(TAG, "Decrypt bỏ qua: chưa có khóa seq=$seq ch=$channelId")
            }
            return null
        }
        val min = NONCE_LEN + TAG_LEN
        if (payload.size <= min) {
            if (decryptFailLogBudget > 0) {
                decryptFailLogBudget--
                Log.e(TAG, "Decrypt payload ngắn ${payload.size} seq=$seq ch=$channelId")
            }
            return null
        }
        return try {
            val nonce = payload.copyOfRange(0, NONCE_LEN)
            val cipherAndTag = payload.copyOfRange(NONCE_LEN, payload.size)
            val cipher = decryptCipher.get()
            cipher.init(Cipher.DECRYPT_MODE, spec, GCMParameterSpec(TAG_LEN * 8, nonce))
            cipher.doFinal(cipherAndTag)
        } catch (e: Exception) {
            if (decryptFailLogBudget > 0) {
                decryptFailLogBudget--
                Log.e(TAG, "Decrypt lỗi seq=$seq ch=$channelId len=${payload.size}: ${e.message}")
            }
            null
        }
    }

    fun parsePairUri(uri: String): Pair<String, String?>? {
        val parts = uri.trim().split(':')
        if (parts.size < 3) return null
        if (!parts[0].equals("sounds", ignoreCase = true)) return null
        if (parts[1] != "v3") return null
        val code = normalizeCode(parts[2])
        if (code.length < 4) return null
        val hostIp = parts.getOrNull(3)?.takeIf { it.isNotBlank() }
        return code to hostIp
    }
}
