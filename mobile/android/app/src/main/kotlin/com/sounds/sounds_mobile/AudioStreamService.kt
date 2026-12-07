package com.sounds.sounds_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

class AudioStreamService : Service() {
    private val running = AtomicBoolean(false)
    private val lifecycleLock = Any()
    /** Tăng mỗi lần STOP — hủy startAll đang xếp hàng. */
    private val lifecycleEpoch = AtomicInteger(0)
    private val ioExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "sounds-svc-io").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var discoveryThread: Thread? = null
    private var audioThread: Thread? = null
    private var playThread: Thread? = null
    private var discoverySocket: DatagramSocket? = null
    private var audioSocket: DatagramSocket? = null
    private var audioTrack: AudioTrack? = null
    /** Track phụ: phát cùng PCM ra BT/tai nghe khi chọn nhiều thiết bị. */
    private val mirrorTracks = mutableListOf<AudioTrack>()
    private var speakerRouter: SpeakerRouter? = null
    private var opusDecoder: OpusDecoder? = null
    private var deviceName: String = "Android"
    private var micSender: MicSender? = null
    private var cameraSender: CameraSender? = null
    private var enableSpeaker = true
    private var enableMic = false
    private var enableCamera = false

    private val hostName = AtomicReference("")
    private val hostAddress = AtomicReference<InetAddress?>(null)
    private val frames = AtomicLong(0)
    private val lost = AtomicLong(0)
    private val decryptFails = AtomicLong(0)
    private val connected = AtomicBoolean(false)
    private val lastHostSeenMs = AtomicLong(0)
    private val expectedSeq = AtomicInteger(-1)
    private val lastQueuedSeq = AtomicInteger(-1)
    /** Mức loa PC đang phát (0..1), dùng duck mic chống vọng. */
    private val speakerPeak = AtomicReference(0f)

    // Hàng đợi PCM theo thứ tự nhận — tránh playLoop chạy vượt seq rồi nuốt hết audio
    private val pcmQueue = ArrayBlockingQueue<ByteArray>(PCM_QUEUE_CAPACITY)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                // Không block main: ANR khi đóng camera/socket/AudioTrack.
                val epoch = lifecycleEpoch.incrementAndGet()
                ioExecutor.execute {
                    try {
                        synchronized(lifecycleLock) { stopAll() }
                    } catch (e: Exception) {
                        Log.e(TAG, "stopAll nền lỗi", e)
                    }
                    mainHandler.post {
                        if (lifecycleEpoch.get() != epoch) return@post
                        try {
                            stopForeground(STOP_FOREGROUND_REMOVE)
                        } catch (e: Exception) {
                            Log.e(TAG, "stopForeground lỗi", e)
                        }
                        stopSelf()
                    }
                }
                return START_NOT_STICKY
            }
            ACTION_UPDATE_CHANNELS -> {
                applyChannelExtras(intent)
                ioExecutor.execute {
                    try {
                        synchronized(lifecycleLock) { applySenders() }
                        mainHandler.post { updateNotification(currentNotifText()) }
                    } catch (e: Exception) {
                        Log.e(TAG, "UPDATE_CHANNELS lỗi", e)
                    }
                }
            }
            ACTION_UPDATE_TRANSPORT -> {
                val mode = intent.getStringExtra(EXTRA_TRANSPORT_MODE)
                    ?: Prefs.transportMode(this)
                Prefs.setTransportMode(this, mode)
                Log.i(TAG, "Transport mode=$mode")
                updateNotification(currentNotifText())
            }
            ACTION_CAMERA_CONTROL -> {
                val facing = intent.getStringExtra(EXTRA_CAMERA_FACING)
                if (facing == "front") {
                    Prefs.setCameraFront(this, true)
                    cameraSender?.setFacing(true)
                } else if (facing == "back") {
                    Prefs.setCameraFront(this, false)
                    cameraSender?.setFacing(false)
                } else if (facing == "toggle") {
                    val next = !Prefs.cameraFront(this)
                    Prefs.setCameraFront(this, next)
                    cameraSender?.setFacing(next)
                }
                if (intent.hasExtra(EXTRA_CAMERA_ROTATION)) {
                    val rot = intent.getIntExtra(EXTRA_CAMERA_ROTATION, -1)
                    if (rot >= 0) {
                        Prefs.setCameraRotation(this, rot)
                        cameraSender?.setRotation(rot)
                    }
                }
                if (intent.getBooleanExtra(EXTRA_CAMERA_ROTATE_CW, false)) {
                    cameraSender?.rotateClockwise()
                    Prefs.setCameraRotation(this, cameraSender?.rotationDegrees() ?: Prefs.cameraRotation(this))
                }
                Log.i(TAG, "Camera control facing=$facing rot=${cameraSender?.rotationDegrees()}")
            }
            ACTION_UPDATE_AUDIO_OUT -> {
                // Prefs đã cập nhật từ UI; chỉ rebuild track.
                ioExecutor.execute {
                    try {
                        synchronized(lifecycleLock) {
                            if (enableSpeaker && running.get()) {
                                rebuildOutputTracks()
                            } else {
                                speakerRouter?.applyRouting(micActive = enableMic, force = true)
                            }
                        }
                        Log.i(TAG, "Audio outputs=${Prefs.audioOutputs(this)}")
                    } catch (e: Exception) {
                        Log.e(TAG, "UPDATE_AUDIO_OUT lỗi", e)
                    }
                }
            }
            ACTION_PAUSE_CAMERA_FOR_SCAN -> {
                val pause = intent.getBooleanExtra(EXTRA_PAUSE_CAMERA, true)
                ioExecutor.execute {
                    try {
                        pauseCameraForScanBlocking(pause)
                    } catch (e: Exception) {
                        Log.e(TAG, "PAUSE_CAMERA_FOR_SCAN lỗi", e)
                    }
                }
            }
            else -> {
                deviceName = intent?.getStringExtra(EXTRA_DEVICE_NAME) ?: deviceName
                applyChannelExtras(intent)
                val pairCode = intent?.getStringExtra(EXTRA_PAIR_CODE)
                    ?: Prefs.pairCode(this)
                if (pairCode.isNotBlank()) {
                    Prefs.setPairCode(this, pairCode)
                    SoundsCrypto.setPairCode(pairCode)
                }
                if (!SoundsCrypto.hasKey()) {
                    Log.e(TAG, "Thiếu mã ghép cặp — không khởi động")
                    stopSelf()
                    return START_NOT_STICKY
                }
                // startForeground phải gọi sớm trên main; phần nặng chạy nền.
                if (!running.get()) {
                    val epoch = lifecycleEpoch.get()
                    startForeground(NOTIF_ID, buildNotification(currentNotifText()))
                    ioExecutor.execute {
                        try {
                            synchronized(lifecycleLock) {
                                if (lifecycleEpoch.get() != epoch) {
                                    Log.i(TAG, "Bỏ startAll vì đã STOP (epoch)")
                                    return@execute
                                }
                                startAll()
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "startAll nền lỗi", e)
                            running.set(false)
                            mainHandler.post {
                                try {
                                    stopForeground(STOP_FOREGROUND_REMOVE)
                                } catch (_: Exception) {
                                }
                                stopSelf()
                            }
                        }
                    }
                } else {
                    val epoch = lifecycleEpoch.get()
                    ioExecutor.execute {
                        try {
                            synchronized(lifecycleLock) {
                                if (lifecycleEpoch.get() != epoch) return@execute
                                applySenders()
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "applySenders nền lỗi", e)
                        }
                    }
                }
            }
        }
        return START_STICKY
    }

    private fun applyChannelExtras(intent: Intent?) {
        if (intent == null) {
            enableSpeaker = Prefs.enableSpeaker(this)
            enableMic = Prefs.enableMic(this)
            enableCamera = Prefs.enableCamera(this)
            return
        }
        if (intent.hasExtra(EXTRA_ENABLE_SPEAKER)) {
            enableSpeaker = intent.getBooleanExtra(EXTRA_ENABLE_SPEAKER, true)
            Prefs.setEnableSpeaker(this, enableSpeaker)
        } else {
            enableSpeaker = Prefs.enableSpeaker(this)
        }
        if (intent.hasExtra(EXTRA_ENABLE_MIC)) {
            enableMic = intent.getBooleanExtra(EXTRA_ENABLE_MIC, false)
            Prefs.setEnableMic(this, enableMic)
        } else {
            enableMic = Prefs.enableMic(this)
        }
        if (intent.hasExtra(EXTRA_ENABLE_CAMERA)) {
            enableCamera = intent.getBooleanExtra(EXTRA_ENABLE_CAMERA, false)
            Prefs.setEnableCamera(this, enableCamera)
        } else {
            enableCamera = Prefs.enableCamera(this)
        }
    }

    /** Nhả/khôi phục CameraSender đồng bộ (chờ stop xong) để quét QR. */
    fun pauseCameraForScanBlocking(pause: Boolean) {
        synchronized(lifecycleLock) {
            if (pause) {
                try {
                    cameraSender?.stop()
                } catch (e: Exception) {
                    Log.e(TAG, "Pause cam cho QR lỗi", e)
                }
                cameraSender = null
                Log.i(TAG, "Tạm dừng CameraSender để quét QR")
            } else if (enableCamera && running.get()) {
                if (cameraSender == null) {
                    cameraSender = CameraSender(this)
                }
                cameraSender?.setHost(hostAddress.get())
                cameraSender?.start()
                Log.i(TAG, "Khôi phục CameraSender sau quét QR")
            }
        }
    }

    private fun currentNotifText(): String {
        val parts = mutableListOf<String>()
        if (enableSpeaker) parts.add("Loa")
        if (enableMic) parts.add("Mic")
        if (enableCamera) parts.add("Cam")
        val via = if (Prefs.isUsbTransport(this)) "USB" else "WiFi"
        val host = hostName.get()
        return if (connected.get() && host.isNotEmpty()) {
            "Đang liên kết $host $via (${parts.joinToString("+")})"
        } else {
            "Chờ PC qua $via (${parts.joinToString("+").ifEmpty { "không kênh" }})"
        }
    }

    private fun applySenders() {
        val addr = hostAddress.get()
        if (enableMic) {
            if (micSender == null) {
                micSender = MicSender()
            }
            micSender?.setHost(addr)
            // Loa + mic cùng lúc → AEC + duck theo mức loa (tránh chồng vọng)
            micSender?.setEchoCancel(
                enabled = enableSpeaker,
                levelProvider = { speakerPeak.get() }
            )
            micSender?.start()
        } else {
            micSender?.stop()
            micSender = null
        }

        if (enableCamera) {
            if (cameraSender == null) {
                cameraSender = CameraSender(this)
            }
            cameraSender?.setHost(addr)
            cameraSender?.start()
        } else {
            cameraSender?.stop()
            cameraSender = null
        }
        // Chỉ cập nhật mode loa khi đổi mic — tránh spam làm giật AudioTrack
        speakerRouter?.forceSpeaker(micActive = enableMic, force = false)
        applyPlaybackVolume()
    }

    private fun applyPlaybackVolume() {
        // Không boost: để dưới 1.0 tránh clip khi PCM PC đã gần full-scale
        val vol = if (enableSpeaker && enableMic) 0.70f else 0.82f
        val tracks = buildList {
            audioTrack?.let { add(it) }
            addAll(mirrorTracks)
        }
        for (track in tracks) {
            try {
                track.setVolume(vol)
            } catch (e: Exception) {
                Log.e(TAG, "setVolume lỗi", e)
            }
        }
    }

    private fun currentCaps(): Int {
        var caps = 0
        if (enableSpeaker) caps = caps or CAP_SPEAKER
        if (enableMic) caps = caps or CAP_MIC
        if (enableCamera) caps = caps or CAP_CAMERA
        return caps
    }

    private fun buildHelloPacket(): ByteArray {
        // Đảm bảo khóa còn trong process (service có thể sống lâu hơn UI)
        if (!SoundsCrypto.hasKey()) {
            val saved = Prefs.pairCode(this)
            if (saved.isNotBlank()) SoundsCrypto.setPairCode(saved)
        }
        val nameBytes = deviceName.toByteArray(Charsets.UTF_8)
        val caps = currentCaps()
        val token = SoundsCrypto.computeAuthToken()
        val hello = ByteArray(16 + nameBytes.size + token.size)
        putIntLE(hello, 0, MAGIC)
        hello[4] = TYPE_HELLO.toByte()
        hello[5] = VERSION.toByte()
        putShortLE(hello, 6, AUDIO_PORT.toShort())
        putShortLE(hello, 8, nameBytes.size.toShort())
        hello[10] = caps.toByte()
        hello[11] = 0
        putShortLE(hello, 12, MIC_PORT.toShort())
        putShortLE(hello, 14, CAMERA_PORT.toShort())
        System.arraycopy(nameBytes, 0, hello, 16, nameBytes.size)
        System.arraycopy(token, 0, hello, 16 + nameBytes.size, token.size)
        return hello
    }

    override fun onDestroy() {
        try {
            synchronized(lifecycleLock) { stopAll() }
        } catch (e: Exception) {
            Log.e(TAG, "onDestroy stopAll lỗi", e)
        }
        try {
            ioExecutor.shutdownNow()
        } catch (_: Exception) {
        }
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun startAll() {
        if (!running.compareAndSet(false, true)) return
        Log.i(TAG, "Bắt đầu receiver low-latency, tên=$deviceName, frame=${FRAME_MS}ms")
        speakerRouter = SpeakerRouter(this).also { router ->
            router.startWatching()
            router.setOnDevicesChanged {
                ioExecutor.execute {
                    try {
                        synchronized(lifecycleLock) {
                            if (enableSpeaker && running.get()) rebuildOutputTracks()
                            else router.applyRouting(micActive = enableMic, force = true)
                        }
                    } catch (e: Exception) {
                        Log.e(TAG, "onDevicesChanged rebuild lỗi", e)
                    }
                }
            }
        }

        opusDecoder = OpusDecoder(SAMPLE_RATE, 2).also { decoder ->
            if (!decoder.start()) {
                Log.w(TAG, "Opus MediaCodec không khả dụng — chỉ nhận PCM")
                decoder.close()
                opusDecoder = null
            }
        }

        try {
            audioSocket = DatagramSocket(null).apply {
                reuseAddress = true
                soTimeout = 2
                receiveBufferSize = 1024 * 1024
                bind(InetSocketAddress(AUDIO_PORT))
            }
            discoverySocket = DatagramSocket(null).apply {
                reuseAddress = true
                broadcast = true
                soTimeout = 500
                bind(InetSocketAddress(DISCOVERY_PORT))
            }
        } catch (e: Exception) {
            Log.e(TAG, "Mở socket lỗi", e)
            running.set(false)
            return
        }

        pcmQueue.clear()
        lastQueuedSeq.set(-1)
        expectedSeq.set(-1)
        frames.set(0)
        lost.set(0)
        if (enableSpeaker) {
            initAudioTrack()
            audioThread = thread(name = "sounds-audio-rx", start = true) { audioReceiveLoop() }
            playThread = thread(name = "sounds-audio-play", start = true) { playLoop() }
        }
        lastHostSeenMs.set(0)
        connected.set(false)
        discoveryThread = thread(name = "sounds-discovery", start = true) { discoveryLoop() }
        applySenders()
    }

    private fun markHostSeen() {
        lastHostSeenMs.set(System.currentTimeMillis())
        val was = connected.getAndSet(true)
        if (!was) {
            updateNotification(currentNotifText())
            Log.i(TAG, "Đã liên kết Host realtime")
        }
    }

    /** Mất ACK/audio quá lâu → báo ngắt (chip UI cập nhật realtime). */
    private fun refreshLinkState(): Boolean {
        if (!running.get()) {
            connected.set(false)
            return false
        }
        val last = lastHostSeenMs.get()
        if (last <= 0L) {
            connected.set(false)
            return false
        }
        val alive = System.currentTimeMillis() - last <= HOST_LINK_TIMEOUT_MS
        val was = connected.getAndSet(alive)
        if (was && !alive) {
            Log.w(TAG, "Mất liên kết Host (timeout ${HOST_LINK_TIMEOUT_MS}ms)")
            updateNotification(currentNotifText())
        }
        return alive
    }

    private fun stopAll() {
        running.set(false)
        connected.set(false)
        lastHostSeenMs.set(0)
        try {
            micSender?.stop()
        } catch (e: Exception) {
            Log.e(TAG, "Stop mic lỗi", e)
        }
        micSender = null
        try {
            cameraSender?.stop()
        } catch (e: Exception) {
            Log.e(TAG, "Stop camera lỗi", e)
        }
        cameraSender = null
        try {
            discoverySocket?.close()
        } catch (e: Exception) {
            Log.e(TAG, "Đóng discovery socket lỗi", e)
        }
        try {
            audioSocket?.close()
        } catch (e: Exception) {
            Log.e(TAG, "Đóng audio socket lỗi", e)
        }
        discoverySocket = null
        audioSocket = null
        discoveryThread = null
        audioThread = null
        playThread = null
        try {
            speakerRouter?.attachTrack(null)
            releaseMirrorTracks()
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.release()
        } catch (e: Exception) {
            Log.e(TAG, "Release AudioTrack lỗi", e)
        }
        audioTrack = null
        try {
            opusDecoder?.close()
        } catch (e: Exception) {
            Log.e(TAG, "Close OpusDecoder lỗi", e)
        }
        opusDecoder = null
        speakerRouter?.stopWatching()
        speakerRouter = null
        pcmQueue.clear()
        lastQueuedSeq.set(-1)
        expectedSeq.set(-1)
        Log.i(TAG, "Đã dừng receiver")
    }

    private fun initAudioTrack() {
        releaseMirrorTracks()
        try {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.release()
        } catch (_: Exception) {
        }
        audioTrack = null

        val minBuf = AudioTrack.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_OUT_STEREO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val bufferSize = (minBuf * 3).coerceAtLeast(PCM_FRAME_BYTES * 6)
        val devices = speakerRouter?.resolveDevices() ?: emptyList()
        val primaryDevice = devices.firstOrNull()?.second

        audioTrack = buildTrack(bufferSize).also { track ->
            if (primaryDevice != null) {
                try {
                    track.setPreferredDevice(primaryDevice)
                } catch (e: Exception) {
                    Log.e(TAG, "preferredDevice primary lỗi", e)
                }
            }
            track.play()
        }

        // Track phụ cho các thiết bị còn lại (phát đồng thời).
        for (i in 1 until devices.size) {
            val device = devices[i].second
            try {
                val mirror = buildTrack(bufferSize)
                mirror.setPreferredDevice(device)
                mirror.play()
                mirrorTracks += mirror
                Log.i(TAG, "Mirror track → ${device.productName}")
            } catch (e: Exception) {
                Log.e(TAG, "Tạo mirror track lỗi", e)
            }
        }

        val all = mutableListOf<AudioTrack>()
        audioTrack?.let { all += it }
        all.addAll(mirrorTracks)
        speakerRouter?.attachTracks(all)
        speakerRouter?.applyRouting(micActive = enableMic, force = true)
        applyPlaybackVolume()
        Log.i(
            TAG,
            "AudioTrack buffer=$bufferSize mirrors=${mirrorTracks.size} out=${Prefs.audioOutputs(this)}"
        )
    }

    private fun buildTrack(bufferSize: Int): AudioTrack {
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val format = AudioFormat.Builder()
            .setSampleRate(SAMPLE_RATE)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
            .build()
        return AudioTrack.Builder()
            .setAudioAttributes(attrs)
            .setAudioFormat(format)
            .setBufferSizeInBytes(bufferSize)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
    }

    private fun releaseMirrorTracks() {
        for (t in mirrorTracks) {
            try {
                t.pause()
                t.flush()
                t.release()
            } catch (e: Exception) {
                Log.e(TAG, "Release mirror lỗi", e)
            }
        }
        mirrorTracks.clear()
    }

    private fun rebuildOutputTracks() {
        if (!enableSpeaker || !running.get()) return
        Log.i(TAG, "Rebuild output tracks ${Prefs.audioOutputs(this)}")
        initAudioTrack()
    }

    private fun discoveryLoop() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
        val recvBuf = ByteArray(2048)
        val packet = DatagramPacket(recvBuf, recvBuf.size)
        var lastBroadcast = 0L

        while (running.get()) {
            try {
                refreshLinkState()
                val now = System.currentTimeMillis()
                if (now - lastBroadcast >= 1500) {
                    if (!SoundsCrypto.hasKey()) {
                        lastBroadcast = now
                        continue
                    }
                    sendHelloEverywhere()
                    lastBroadcast = now
                }

                try {
                    discoverySocket?.receive(packet)
                    handleDiscovery(recvBuf, packet.length, packet.address)
                } catch (_: java.net.SocketTimeoutException) {
                }
            } catch (e: Exception) {
                if (running.get()) {
                    Log.e(TAG, "discoveryLoop lỗi", e)
                    try {
                        Thread.sleep(100)
                    } catch (_: InterruptedException) {
                    }
                }
            }
        }
    }

    /** Gửi HELLO broadcast toàn cục + từng subnet (USB tethering / WiFi). */
    private fun sendHelloEverywhere() {
        val hello = buildHelloPacket()
        val socket = discoverySocket ?: return
        val usbMode = Prefs.isUsbTransport(this)
        val targets = linkedSetOf<InetAddress>()

        try {
            targets.add(InetAddress.getByName("255.255.255.255"))
        } catch (_: Exception) {
        }

        try {
            val ifaces = java.net.NetworkInterface.getNetworkInterfaces()
            while (ifaces.hasMoreElements()) {
                val ni = ifaces.nextElement()
                if (!ni.isUp || ni.isLoopback) continue
                val name = ni.name.lowercase()
                val isUsb = name.contains("rndis") || name.contains("usb") ||
                    name.contains("ncm") || name.contains("eth")
                val isWifi = name.contains("wlan") || name.contains("wifi") ||
                    name.contains("ap")
                // USB mode: chỉ HELLO qua USB — tránh Host thấy 2 IP rồi stream lệch
                if (usbMode && isWifi && !isUsb) continue
                if (!usbMode && isUsb && !isWifi) {
                    // WiFi mode: bỏ qua iface USB nếu có
                    continue
                }
                for (addr in ni.interfaceAddresses) {
                    val local = addr.address
                    if (local !is java.net.Inet4Address) continue
                    val prefix = addr.networkPrefixLength.toInt()
                    broadcastFor(local, prefix)?.let { targets.add(it) }
                    guessGateways(local)?.forEach { targets.add(it) }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Liệt kê interface HELLO lỗi", e)
        }

        if (usbMode) {
            // Không gửi 255.255.255.255 khi USB (dễ lộ sang WiFi)
            targets.removeAll { it.hostAddress == "255.255.255.255" }
            listOf("192.168.42.129", "192.168.42.1", "192.168.137.1").forEach { ip ->
                try {
                    targets.add(InetAddress.getByName(ip))
                } catch (_: Exception) {
                }
            }
        }

        for (dest in targets) {
            try {
                socket.send(DatagramPacket(hello, hello.size, dest, DISCOVERY_PORT))
            } catch (e: Exception) {
                Log.d(TAG, "HELLO tới $dest lỗi: ${e.message}")
            }
        }
        if (usbMode) {
            Log.d(TAG, "HELLO USB tới ${targets.size} đích")
        }
    }

    private fun broadcastFor(local: java.net.Inet4Address, prefixLen: Int): InetAddress? {
        if (prefixLen !in 1..30) return null
        try {
            val raw = local.address
            val maskBits = (0xffffffff.toInt() shl (32 - prefixLen))
            val ipInt = ((raw[0].toInt() and 0xff) shl 24) or
                ((raw[1].toInt() and 0xff) shl 16) or
                ((raw[2].toInt() and 0xff) shl 8) or
                (raw[3].toInt() and 0xff)
            val bcast = ipInt or maskBits.inv()
            val bytes = byteArrayOf(
                ((bcast ushr 24) and 0xff).toByte(),
                ((bcast ushr 16) and 0xff).toByte(),
                ((bcast ushr 8) and 0xff).toByte(),
                (bcast and 0xff).toByte()
            )
            return InetAddress.getByAddress(bytes)
        } catch (e: Exception) {
            Log.e(TAG, "broadcastFor lỗi", e)
            return null
        }
    }

    private fun guessGateways(local: java.net.Inet4Address): List<InetAddress>? {
        return try {
            val raw = local.address.copyOf()
            val out = mutableListOf<InetAddress>()
            raw[3] = 1
            out.add(InetAddress.getByAddress(raw.copyOf()))
            raw[3] = 129.toByte()
            out.add(InetAddress.getByAddress(raw.copyOf()))
            out
        } catch (_: Exception) {
            null
        }
    }

    private fun handleDiscovery(buf: ByteArray, length: Int, from: InetAddress) {
        if (length < 10) return
        if (getIntLE(buf, 0) != MAGIC) return
        val type = buf[4].toInt() and 0xff
        val version = buf[5].toInt() and 0xff
        if (version < 1 || version > VERSION) return

        if (type == TYPE_ACK) {
            val nameLen = getShortLE(buf, 8)
            if (length < 10 + nameLen) return
            val name = if (nameLen > 0) {
                String(buf, 10, nameLen, Charsets.UTF_8)
            } else {
                from.hostAddress ?: ""
            }
            if (version >= 3) {
                val authOffset = 10 + nameLen
                if (length < authOffset + 8) {
                    Log.e(TAG, "ACK thiếu token từ $from")
                    return
                }
                if (!SoundsCrypto.verifyAuthToken(buf, authOffset)) {
                    Log.e(TAG, "ACK sai mã từ $from — bỏ qua")
                    return
                }
            }
            hostName.set(name)
            hostAddress.set(from)
            val wasConnected = connected.get()
            markHostSeen()
            micSender?.setHost(from)
            cameraSender?.setHost(from)
            if (!wasConnected) {
                applySenders()
                if (enableSpeaker) {
                    speakerRouter?.forceSpeaker(micActive = enableMic, force = true)
                }
                Log.i(TAG, "Nhận ACK từ $name ($from)")
            }
        }
    }

    private fun audioReceiveLoop() {
        // Nhân riêng nhận UDP — ưu tiên cao
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        try {
            Thread.currentThread().priority = Thread.MAX_PRIORITY
        } catch (_: Exception) {
        }

        val buf = ByteArray(65535)
        val packet = DatagramPacket(buf, buf.size)

        while (running.get()) {
            try {
                audioSocket?.receive(packet)
                if (packet.length < AUDIO_HEADER) continue
                if (getIntLE(buf, 0) != MAGIC) continue
                if ((buf[4].toInt() and 0xff) != TYPE_AUDIO) continue

                val flags = buf[6].toInt() and 0xff
                val seq = getIntLE(buf, 8)
                val payloadLen = getShortLE(buf, 20)
                if (packet.length < AUDIO_HEADER + payloadLen) continue

                val prevQueued = lastQueuedSeq.get()
                // Host restart / seq reset về 0 → nhận lại từ đầu
                if (prevQueued >= 0 && seq < prevQueued - 1000) {
                    Log.w(TAG, "Seq reset ($prevQueued → $seq), xóa queue")
                    lastQueuedSeq.set(-1)
                    pcmQueue.clear()
                } else if (prevQueued >= 0 && seq <= prevQueued) {
                    continue
                } else if (prevQueued >= 0 && seq > prevQueued + 1) {
                    lost.addAndGet((seq - prevQueued - 1).toLong())
                }

                // Copy PCM thẳng, tránh pool phức tạp gây lỗi kích thước
                val pcm: ByteArray = if ((flags and FLAG_ENCRYPTED) != 0) {
                    val enc = ByteArray(payloadLen)
                    System.arraycopy(buf, AUDIO_HEADER, enc, 0, payloadLen)
                    SoundsCrypto.decrypt(seq, TYPE_AUDIO, enc) ?: continue
                } else if ((flags and FLAG_PCM) != 0) {
                    val owned = ByteArray(payloadLen)
                    System.arraycopy(buf, AUDIO_HEADER, owned, 0, payloadLen)
                    owned
                } else {
                    val slice = ByteArray(payloadLen)
                    System.arraycopy(buf, AUDIO_HEADER, slice, 0, payloadLen)
                    opusDecoder?.decode(slice) ?: continue
                }

                lastQueuedSeq.set(seq)
                expectedSeq.set(seq)
                val n = frames.incrementAndGet()
                if (n == 1L || n % 500L == 0L) {
                    Log.i(TAG, "Loa rx=$n lost=${lost.get()} q=${pcmQueue.size}")
                }
                markHostSeen()

                // Bắt kịp một lần khi trễ tích quá (~90ms+), giữ lại prebuffer để không giật
                if (pcmQueue.size >= PLAY_CATCHUP_FRAMES) {
                    var dropped = 0
                    while (pcmQueue.size > PLAY_PREBUFFER_FRAMES) {
                        if (pcmQueue.poll() == null) break
                        dropped++
                    }
                    if (dropped > 0) {
                        Log.i(TAG, "Catch-up bỏ $dropped frame, q=${pcmQueue.size}")
                    }
                }

                if (!pcmQueue.offer(pcm)) {
                    pcmQueue.poll()
                    pcmQueue.offer(pcm)
                }
            } catch (_: java.net.SocketTimeoutException) {
            } catch (e: Exception) {
                if (running.get()) {
                    Log.e(TAG, "audioReceiveLoop lỗi", e)
                }
            }
        }
    }

    private fun playLoop() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        try {
            Thread.currentThread().priority = Thread.MAX_PRIORITY
        } catch (_: Exception) {
        }

        var started = false
        var idlePolls = 0

        while (running.get()) {
            try {
                ensureAudioTrackPlaying()

                if (!started) {
                    if (pcmQueue.size < PLAY_PREBUFFER_FRAMES) {
                        Thread.sleep(2)
                        continue
                    }
                    started = true
                    Log.i(TAG, "Play bắt đầu, queue=${pcmQueue.size}")
                }

                val pcm = pcmQueue.poll(15, TimeUnit.MILLISECONDS)
                if (pcm == null) {
                    idlePolls++
                    // Ghi silence để AudioTrack không underrun (tránh tiếng rè/pop)
                    writePcm(ByteArray(PCM_FRAME_BYTES))
                    if (idlePolls > 100) {
                        started = false
                        idlePolls = 0
                        Log.w(TAG, "Play underrun lâu, chờ prebuffer lại")
                    }
                    continue
                }
                idlePolls = 0
                if (pcm.size != PCM_FRAME_BYTES) {
                    Log.w(TAG, "Frame lệch ${pcm.size} (expect $PCM_FRAME_BYTES), pad/cắt")
                    val fixed = ByteArray(PCM_FRAME_BYTES)
                    System.arraycopy(pcm, 0, fixed, 0, minOf(pcm.size, PCM_FRAME_BYTES))
                    writePcm(fixed)
                } else {
                    writePcm(pcm)
                }
            } catch (e: Exception) {
                if (running.get()) {
                    Log.e(TAG, "playLoop lỗi", e)
                    try {
                        Thread.sleep(2)
                    } catch (_: InterruptedException) {
                    }
                }
            }
        }
    }

    private fun ensureAudioTrackPlaying() {
        val track = audioTrack ?: return
        try {
            if (track.playState != AudioTrack.PLAYSTATE_PLAYING) {
                Log.w(TAG, "AudioTrack state=${track.playState}, play() lại")
                track.play()
            }
            for (m in mirrorTracks) {
                if (m.playState != AudioTrack.PLAYSTATE_PLAYING) {
                    try {
                        m.play()
                    } catch (_: Exception) {
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "ensureAudioTrackPlaying lỗi", e)
            try {
                initAudioTrack()
            } catch (e2: Exception) {
                Log.e(TAG, "initAudioTrack lại lỗi", e2)
            }
        }
    }

    private fun writePcm(pcm: ByteArray) {
        // Hạ biên độ PCM (không boost) + soft-limit — giảm rè do clip loa ĐT
        val out = attenuatePcm(pcm, PLAYBACK_PCM_GAIN)
        noteSpeakerLevel(out)
        val track = audioTrack ?: return
        var offset = 0
        while (offset < out.size) {
            val written = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                track.write(out, offset, out.size - offset, AudioTrack.WRITE_BLOCKING)
            } else {
                track.write(out, offset, out.size - offset)
            }
            if (written < 0) {
                Log.e(TAG, "AudioTrack.write lỗi code=$written")
                try {
                    track.play()
                } catch (_: Exception) {
                }
                break
            }
            if (written == 0) break
            offset += written
        }
        // Mirror: non-blocking để BT chậm không kẹt loa máy.
        for (m in mirrorTracks) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    m.write(out, 0, out.size, AudioTrack.WRITE_NON_BLOCKING)
                } else {
                    m.write(out, 0, out.size)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Mirror write lỗi", e)
            }
        }
    }

    /** gain < 1: giảm âm; soft-clip nhẹ nếu vẫn vượt biên. */
    private fun attenuatePcm(pcm: ByteArray, gain: Float): ByteArray {
        if (pcm.isEmpty()) return pcm
        if (gain >= 0.999f) return pcm
        val out = ByteArray(pcm.size)
        var i = 0
        while (i + 1 < pcm.size) {
            val s = ((pcm[i].toInt() and 0xff) or (pcm[i + 1].toInt() shl 8)).toShort().toInt()
            var v = (s * gain).toInt()
            // Soft limit gần đỉnh thay vì hard clip
            if (v > 30000) v = 30000 + (v - 30000) / 4
            if (v < -30000) v = -30000 + (v + 30000) / 4
            v = v.coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out[i] = (v and 0xff).toByte()
            out[i + 1] = ((v shr 8) and 0xff).toByte()
            i += 2
        }
        return out
    }

    private fun noteSpeakerLevel(pcm: ByteArray) {
        var peak = 0
        var i = 0
        while (i + 1 < pcm.size) {
            val s = ((pcm[i].toInt() and 0xff) or (pcm[i + 1].toInt() shl 8)).toShort()
            val a = kotlin.math.abs(s.toInt())
            if (a > peak) peak = a
            i += 4 // stereo: lấy sample L mỗi frame
        }
        val level = (peak / 32768f).coerceIn(0f, 1f)
        val prev = speakerPeak.get()
        // Attack nhanh, decay chậm — duck mic kịp khi có tiếng loa
        val next = if (level > prev) level else prev * 0.88f + level * 0.12f
        speakerPeak.set(next)
    }

    private fun buildNotification(text: String): Notification {
        val channelId = "sounds_playback"
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "Sounds phát nhạc",
                NotificationManager.IMPORTANCE_LOW
            )
            nm.createNotificationChannel(channel)
        }

        val launch = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stop = PendingIntent.getService(
            this,
            1,
            Intent(this, AudioStreamService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
                .setContentTitle("Sounds")
                .setContentText(text)
                .setSmallIcon(R.drawable.ic_sounds_notification)
                .setContentIntent(launch)
                .addAction(Notification.Action.Builder(null, "Dừng", stop).build())
                .setOngoing(true)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setContentTitle("Sounds")
                .setContentText(text)
                .setSmallIcon(R.drawable.ic_sounds_notification)
                .setContentIntent(launch)
                .setOngoing(true)
                .build()
        }
    }

    private fun updateNotification(text: String) {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIF_ID, buildNotification(text))
    }

    companion object {
        private const val TAG = "AudioStreamService"
        const val ACTION_STOP = "com.sounds.sounds_mobile.STOP"
        const val ACTION_UPDATE_CHANNELS = "com.sounds.sounds_mobile.UPDATE_CHANNELS"
        const val ACTION_UPDATE_TRANSPORT = "com.sounds.sounds_mobile.UPDATE_TRANSPORT"
        const val ACTION_CAMERA_CONTROL = "com.sounds.sounds_mobile.CAMERA_CONTROL"
        const val ACTION_UPDATE_AUDIO_OUT = "com.sounds.sounds_mobile.UPDATE_AUDIO_OUT"
        const val ACTION_PAUSE_CAMERA_FOR_SCAN = "com.sounds.sounds_mobile.PAUSE_CAMERA_FOR_SCAN"
        const val EXTRA_DEVICE_NAME = "deviceName"
        const val EXTRA_PAUSE_CAMERA = "pauseCamera"
        const val EXTRA_ENABLE_SPEAKER = "enableSpeaker"
        const val EXTRA_ENABLE_MIC = "enableMic"
        const val EXTRA_ENABLE_CAMERA = "enableCamera"
        const val EXTRA_PAIR_CODE = "pairCode"
        const val EXTRA_TRANSPORT_MODE = "transportMode"
        const val EXTRA_CAMERA_FACING = "cameraFacing"
        const val EXTRA_CAMERA_ROTATION = "cameraRotation"
        const val EXTRA_CAMERA_ROTATE_CW = "cameraRotateCw"
        const val EXTRA_AUDIO_OUTPUT = "audioOutput"
        const val NOTIF_ID = 42

        const val MAGIC = 0x534E4453
        const val VERSION = 3
        const val TYPE_HELLO = 1
        const val TYPE_ACK = 2
        const val TYPE_AUDIO = 10
        const val FLAG_PCM = 1
        const val FLAG_ENCRYPTED = 2
        const val CAP_SPEAKER = 1
        const val CAP_MIC = 2
        const val CAP_CAMERA = 4
        const val DISCOVERY_PORT = 51200
        const val AUDIO_PORT = 51201
        const val MIC_PORT = 51203
        const val CAMERA_PORT = 51204
        const val SAMPLE_RATE = 48000
        const val FRAME_MS = 10
        const val PCM_FRAME_BYTES = SAMPLE_RATE * FRAME_MS / 1000 * 2 * 2
        const val AUDIO_HEADER = 22
        const val PCM_QUEUE_CAPACITY = 20
        const val PLAY_PREBUFFER_FRAMES = 6 // ~60ms — giảm rè khi WiFi jitter
        const val PLAY_CATCHUP_FRAMES = 12 // ~120ms → bắt kịp xuống prebuffer
        const val PLAY_MAX_BUFFER_FRAMES = 14
        /** < 1.0: không boost, chừa headroom chống rè clip */
        const val PLAYBACK_PCM_GAIN = 0.72f
        const val HOST_LINK_TIMEOUT_MS = 4000L

        @Volatile
        var instance: AudioStreamService? = null
            private set

        fun statusMap(): Map<String, Any?> {
            val svc = instance
            val linked = svc?.refreshLinkState() == true
            val lastSeen = svc?.lastHostSeenMs?.get() ?: 0L
            val age = if (lastSeen > 0L) System.currentTimeMillis() - lastSeen else -1L
            return mapOf(
                "running" to (svc?.running?.get() == true),
                "connected" to linked,
                "hostName" to (svc?.hostName?.get() ?: ""),
                "linkAgeMs" to age,
                "frames" to (svc?.frames?.get() ?: 0L),
                "lost" to (svc?.lost?.get() ?: 0L),
                "enableSpeaker" to (svc?.enableSpeaker ?: true),
                "enableMic" to (svc?.enableMic ?: false),
                "enableCamera" to (svc?.enableCamera ?: false),
                "micFrames" to (svc?.micSender?.framesSent() ?: 0L),
                "camFrames" to (svc?.cameraSender?.framesSent() ?: 0L),
                "cameraFront" to (svc?.cameraSender?.isFront() ?: true),
                "cameraRotation" to (svc?.cameraSender?.rotationDegrees() ?: 0),
                "paired" to SoundsCrypto.hasKey(),
                "decryptFails" to (svc?.decryptFails?.get() ?: 0L),
                "transportMode" to (svc?.let { Prefs.transportMode(it) } ?: Prefs.TRANSPORT_WIFI),
                "audioOutput" to (svc?.let { Prefs.audioOutput(it) } ?: Prefs.AUDIO_OUT_BUILTIN),
                "audioOutputs" to (svc?.let { Prefs.audioOutputs(it).toList() }
                    ?: listOf(Prefs.AUDIO_OUT_BUILTIN))
            )
        }

        private fun putIntLE(buf: ByteArray, offset: Int, value: Int) {
            ByteBuffer.wrap(buf, offset, 4).order(ByteOrder.LITTLE_ENDIAN).putInt(value)
        }

        private fun putShortLE(buf: ByteArray, offset: Int, value: Short) {
            ByteBuffer.wrap(buf, offset, 2).order(ByteOrder.LITTLE_ENDIAN).putShort(value)
        }

        private fun getIntLE(buf: ByteArray, offset: Int): Int =
            ByteBuffer.wrap(buf, offset, 4).order(ByteOrder.LITTLE_ENDIAN).int

        private fun getShortLE(buf: ByteArray, offset: Int): Int =
            ByteBuffer.wrap(buf, offset, 2).order(ByteOrder.LITTLE_ENDIAN).short.toInt() and 0xffff
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
    }
}
