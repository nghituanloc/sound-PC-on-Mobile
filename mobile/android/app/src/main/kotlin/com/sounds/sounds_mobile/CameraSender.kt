package com.sounds.sounds_mobile

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.util.Size
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

/**
 * Camera2 JPEG → TCP Host:51204
 * Hỗ trợ đổi trước/sau và xoay 0/90/180/270.
 */
class CameraSender(private val context: Context) {
    private val running = AtomicBoolean(false)
    private val host = AtomicReference<InetAddress?>(null)
    private val frames = AtomicLong(0)
    private var seq = 0
    private val frameWidth = AtomicInteger(WIDTH)
    private val frameHeight = AtomicInteger(HEIGHT)
    private val useFront = AtomicBoolean(true)
    private val userRotation = AtomicInteger(0) // 0,90,180,270
    private val sensorOrientation = AtomicInteger(90)
    private val reopenRequested = AtomicBoolean(false)

    private var cameraThread: HandlerThread? = null
    private var handler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var socket: Socket? = null
    private var sendThread: Thread? = null
    private val jpegQueue = ArrayDeque<ByteArray>()
    private val queueLock = Object()

    fun setHost(address: InetAddress?) {
        host.set(address)
    }

    fun framesSent(): Long = frames.get()

    fun isFront(): Boolean = useFront.get()

    fun rotationDegrees(): Int = userRotation.get()

    fun setFacing(front: Boolean) {
        if (useFront.getAndSet(front) == front) return
        Log.i(TAG, "Đổi camera: ${if (front) "trước" else "sau"}")
        if (running.get()) {
            reopenRequested.set(true)
            handler?.post { reopenCamera() }
        }
    }

    fun toggleFacing() {
        setFacing(!useFront.get())
    }

    /** Xoay thêm 90 độ theo chiều kim đồng hồ. */
    fun rotateClockwise() {
        val next = (userRotation.get() + 90) % 360
        setRotation(next)
    }

    fun setRotation(degrees: Int) {
        val d = ((degrees % 360) + 360) % 360
        val normalized = when {
            d < 45 || d >= 315 -> 0
            d < 135 -> 90
            d < 225 -> 180
            else -> 270
        }
        userRotation.set(normalized)
        Prefs.setCameraRotation(context, normalized)
        Log.i(TAG, "Xoay camera = $normalized")
    }

    fun start() {
        if (!running.compareAndSet(false, true)) return
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA)
            != PackageManager.PERMISSION_GRANTED
        ) {
            Log.e(TAG, "Chưa có quyền CAMERA")
            running.set(false)
            return
        }
        useFront.set(Prefs.cameraFront(context))
        userRotation.set(Prefs.cameraRotation(context))
        frames.set(0)
        seq = 0
        cameraThread = HandlerThread("sounds-cam").also { it.start() }
        handler = Handler(cameraThread!!.looper)
        sendThread = thread(name = "sounds-cam-tcp", start = true) { tcpLoop() }
        handler?.post { openCamera() }
        Log.i(TAG, "CameraSender start front=${useFront.get()} rot=${userRotation.get()}")
    }

    fun stop() {
        running.set(false)
        closeCameraOnly()
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
        cameraThread?.quitSafely()
        cameraThread = null
        handler = null
        sendThread = null
        synchronized(queueLock) { jpegQueue.clear() }
        Log.i(TAG, "CameraSender stop")
    }

    private fun closeCameraOnly() {
        try {
            session?.close()
        } catch (_: Exception) {
        }
        session = null
        try {
            cameraDevice?.close()
        } catch (_: Exception) {
        }
        cameraDevice = null
        try {
            imageReader?.close()
        } catch (_: Exception) {
        }
        imageReader = null
    }

    private fun reopenCamera() {
        if (!running.get()) return
        closeCameraOnly()
        synchronized(queueLock) { jpegQueue.clear() }
        openCamera()
        reopenRequested.set(false)
    }

    private fun openCamera() {
        try {
            val cm = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val wantFront = useFront.get()
            val id = cm.cameraIdList.firstOrNull { camId ->
                val facing = cm.getCameraCharacteristics(camId)
                    .get(CameraCharacteristics.LENS_FACING)
                if (wantFront) facing == CameraCharacteristics.LENS_FACING_FRONT
                else facing == CameraCharacteristics.LENS_FACING_BACK
            } ?: cm.cameraIdList.firstOrNull()

            if (id == null) {
                Log.e(TAG, "Không tìm thấy camera")
                running.set(false)
                return
            }

            val chars = cm.getCameraCharacteristics(id)
            sensorOrientation.set(
                chars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            )
            val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val size = chooseSize(map?.getOutputSizes(ImageFormat.JPEG))

            frameWidth.set(size.width)
            frameHeight.set(size.height)
            imageReader = ImageReader.newInstance(size.width, size.height, ImageFormat.JPEG, 2)
            imageReader?.setOnImageAvailableListener({ reader ->
                val image = reader.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val buf = image.planes[0].buffer
                    val bytes = ByteArray(buf.remaining())
                    buf.get(bytes)
                    val processed = transformJpeg(bytes)
                    synchronized(queueLock) {
                        if (jpegQueue.size > 2) jpegQueue.removeFirst()
                        jpegQueue.addLast(processed)
                        queueLock.notifyAll()
                    }
                } finally {
                    image.close()
                }
            }, handler)

            if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA)
                != PackageManager.PERMISSION_GRANTED
            ) {
                running.set(false)
                return
            }

            cm.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    startSession(camera)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    cameraDevice = null
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    Log.e(TAG, "Camera error=$error")
                    camera.close()
                    cameraDevice = null
                }
            }, handler)
            Log.i(
                TAG,
                "Mở camera $id front=$wantFront ${size.width}x${size.height} sensor=${sensorOrientation.get()}"
            )
        } catch (e: Exception) {
            Log.e(TAG, "openCamera lỗi", e)
            running.set(false)
        }
    }

    private fun startSession(camera: CameraDevice) {
        try {
            val surface = imageReader!!.surface
            camera.createCaptureSession(
                listOf(surface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(s: CameraCaptureSession) {
                        session = s
                        val jpegOrientation = computeJpegOrientation()
                        val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                            addTarget(surface)
                            set(
                                CaptureRequest.CONTROL_AF_MODE,
                                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                            )
                            set(CaptureRequest.JPEG_QUALITY, 70.toByte())
                            set(CaptureRequest.JPEG_ORIENTATION, jpegOrientation)
                        }
                        s.setRepeatingRequest(req.build(), null, handler)
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        Log.e(TAG, "CaptureSession configure failed")
                    }
                },
                handler
            )
        } catch (e: Exception) {
            Log.e(TAG, "startSession lỗi", e)
        }
    }

    private fun computeJpegOrientation(): Int {
        // Điện thoại portrait: căn sensor + xoay người dùng
        val sensor = sensorOrientation.get()
        val user = userRotation.get()
        return if (useFront.get()) {
            (sensor - user + 360) % 360
        } else {
            (sensor + user) % 360
        }
    }

    private fun transformJpeg(src: ByteArray): ByteArray {
        val rot = userRotation.get()
        val front = useFront.get()
        // JPEG_ORIENTATION đã set; vẫn xoay bitmap nếu cần đảm bảo đúng chiều trên PC
        // Mirror cam trước cho tự nhiên (selfie)
        if (rot == 0 && !front) return src

        return try {
            val bmp = BitmapFactory.decodeByteArray(src, 0, src.size) ?: return src
            val matrix = Matrix()
            if (front) {
                matrix.postScale(-1f, 1f)
            }
            if (rot != 0) {
                matrix.postRotate(rot.toFloat())
            }
            val out = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, matrix, true)
            if (out !== bmp) bmp.recycle()

            // Cập nhật kích thước sau xoay
            frameWidth.set(out.width)
            frameHeight.set(out.height)

            val baos = ByteArrayOutputStream()
            out.compress(Bitmap.CompressFormat.JPEG, 70, baos)
            out.recycle()
            baos.toByteArray()
        } catch (e: Exception) {
            Log.e(TAG, "transformJpeg lỗi", e)
            src
        }
    }

    private fun chooseSize(sizes: Array<Size>?): Size {
        if (sizes == null || sizes.isEmpty()) return Size(640, 480)
        return sizes
            .filter { it.width <= 640 && it.height <= 480 }
            .maxByOrNull { it.width * it.height }
            ?: sizes.minByOrNull { kotlin.math.abs(it.width * it.height - 640 * 480) }
            ?: Size(640, 480)
    }

    private fun tcpLoop() {
        val header = ByteArray(VIDEO_HEADER)
        while (running.get()) {
            try {
                val addr = host.get()
                if (addr == null) {
                    Thread.sleep(100)
                    continue
                }
                if (socket == null || socket?.isConnected != true) {
                    try {
                        socket?.close()
                    } catch (_: Exception) {
                    }
                    socket = Socket()
                    socket!!.connect(InetSocketAddress(addr, CAMERA_PORT), 3000)
                    socket!!.tcpNoDelay = true
                    Log.i(TAG, "TCP camera tới $addr:$CAMERA_PORT")
                }

                val jpeg: ByteArray? = synchronized(queueLock) {
                    if (jpegQueue.isEmpty()) {
                        queueLock.wait(50)
                        null
                    } else {
                        jpegQueue.removeFirst()
                    }
                }
                if (jpeg == null) continue

                putIntLE(header, 0, MAGIC)
                header[4] = TYPE_VIDEO.toByte()
                header[5] = VERSION.toByte()
                header[6] = 0
                header[7] = 0
                putIntLE(header, 8, seq++)
                putShortLE(header, 12, frameWidth.get().toShort())
                putShortLE(header, 14, frameHeight.get().toShort())
                putIntLE(header, 16, jpeg.size)

                val out = socket!!.getOutputStream()
                out.write(header)
                out.write(jpeg)
                out.flush()
                frames.incrementAndGet()
                Thread.sleep(1000L / FPS)
            } catch (e: Exception) {
                if (running.get()) {
                    Log.e(TAG, "tcpLoop lỗi", e)
                    try {
                        socket?.close()
                    } catch (_: Exception) {
                    }
                    socket = null
                    try {
                        Thread.sleep(500)
                    } catch (_: InterruptedException) {
                    }
                }
            }
        }
    }

    companion object {
        private const val TAG = "CameraSender"
        private const val MAGIC = 0x534E4453
        private const val VERSION = 3
        private const val TYPE_VIDEO = 20
        private const val CAMERA_PORT = 51204
        private const val VIDEO_HEADER = 20
        private const val WIDTH = 640
        private const val HEIGHT = 480
        private const val FPS = 15

        private fun putIntLE(buf: ByteArray, offset: Int, value: Int) {
            ByteBuffer.wrap(buf, offset, 4).order(ByteOrder.LITTLE_ENDIAN).putInt(value)
        }

        private fun putShortLE(buf: ByteArray, offset: Int, value: Short) {
            ByteBuffer.wrap(buf, offset, 2).order(ByteOrder.LITTLE_ENDIAN).putShort(value)
        }
    }
}
