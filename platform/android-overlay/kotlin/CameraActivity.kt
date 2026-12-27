package com.tosh.local_chat

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.TotalCaptureResult
import android.graphics.Bitmap
import android.os.Looper
import android.util.Log
import android.media.ImageReader
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.util.Size
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.TextView
import java.io.File

/**
 * The app's own camera (from Journal): one photo, written to the file named in the "path" extra.
 *
 * It is only used when the device has no camera app that answers Android's "take a picture" request,
 * which is what the user met ("camera application isn't being called ... gives me an error instead").
 * A phone with a proper camera app still gets that app, which is better than this in every way.
 *
 * Plain Camera2 and plain views: no library, no animation, black and white controls that read on e-ink.
 * The screen is held upright (see the manifest), so the photo's turn is simply the sensor's.
 */
class CameraActivity : Activity() {
    private lateinit var texture: TextureView
    private lateinit var note: TextView
    private lateinit var shutter: Button
    private var camera: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var preview = Size(1280, 720)
    private var sensorTurn = 90
    private var out: File? = null
    private var taking = false
    private var closed = false
    private var saved = false
    private val ui = Handler(Looper.getMainLooper())

    private fun say(what: String) = Log.i("LocalChat", "camera: $what")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val path = intent.getStringExtra("path") ?: ""
        if (path.isEmpty()) {
            fail("No place was given for the photo.")
            return
        }
        out = File(path)

        val root = FrameLayout(this)
        root.setBackgroundColor(Color.BLACK)
        texture = TextureView(this)
        root.addView(texture, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER))

        note = TextView(this)
        note.setTextColor(Color.WHITE)
        note.textSize = 15f
        note.gravity = Gravity.CENTER
        note.setPadding(24, 24, 24, 24)
        root.addView(note, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP))

        val d = resources.displayMetrics.density
        shutter = Button(this)
        shutter.text = "Take photo"
        shutter.isAllCaps = false
        shutter.textSize = 17f
        shutter.setTextColor(Color.BLACK)
        shutter.setBackgroundColor(Color.WHITE)
        shutter.isEnabled = false
        shutter.setOnClickListener { shoot() }
        val sl = FrameLayout.LayoutParams((180 * d).toInt(), (56 * d).toInt(), Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL)
        sl.bottomMargin = (28 * d).toInt()
        root.addView(shutter, sl)

        val cancel = Button(this)
        cancel.text = "Cancel"
        cancel.isAllCaps = false
        cancel.textSize = 14f
        cancel.setTextColor(Color.WHITE)
        cancel.setBackgroundColor(Color.BLACK)
        cancel.setOnClickListener { onBackPressed() }
        val cl = FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, (48 * d).toInt(), Gravity.BOTTOM or Gravity.START)
        cl.bottomMargin = (32 * d).toInt()
        cl.leftMargin = (10 * d).toInt()
        root.addView(cancel, cl)

        setContentView(root)
    }

    override fun onResume() {
        super.onResume()
        if (out == null || closed) return
        val t = HandlerThread("local-chat-camera")
        t.start()
        thread = t
        handler = Handler(t.looper)
        if (texture.isAvailable) {
            open()
        } else {
            texture.surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(s: SurfaceTexture, w: Int, h: Int) = open()
                override fun onSurfaceTextureSizeChanged(s: SurfaceTexture, w: Int, h: Int) {}
                override fun onSurfaceTextureDestroyed(s: SurfaceTexture): Boolean = true
                override fun onSurfaceTextureUpdated(s: SurfaceTexture) {}
            }
        }
    }

    override fun onPause() {
        ui.removeCallbacksAndMessages(null)
        shut()
        super.onPause()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (closed) return
        if (taking) {
            fail("The camera was closed before it handed over the photo.")
        } else {
            setResult(RESULT_CANCELED)
            finish()
        }
    }

    /** Ends with the photo in place. Called once, from whichever way of taking it got there first. */
    private fun done(how: String) {
        if (closed) return
        val f = out
        if (f == null || !f.exists() || f.length() <= 0L) {
            fail("The photo was taken but its file is empty.")
            return
        }
        say("saved " + f.length() + " bytes (" + how + ")")
        closed = true
        setResult(RESULT_OK)
        finish()
    }

    /**
     * The fallback when the camera never hands over its full photo (seen on the Mudita, Nov 28 2026: the
     * shutter worked and nothing was kept): the live picture as it is on screen, which is smaller but is
     * a photo. Runs on the screen's thread.
     */
    private fun keepLive(why: String) {
        if (closed || saved) return
        say("full photo did not arrive (" + why + "): keeping the live picture")
        try {
            val bmp: Bitmap? = texture.getBitmap(preview.height, preview.width)
            val f = out
            if (bmp == null || f == null) {
                fail("The camera did not hand over the photo (" + why + ").")
                return
            }
            f.parentFile?.mkdirs()
            f.outputStream().use { bmp.compress(Bitmap.CompressFormat.JPEG, 92, it) }
            bmp.recycle()
            saved = true
            done("live picture")
        } catch (e: Exception) {
            fail("The camera did not hand over the photo (" + why + "), and the live picture could not be kept: " + (e.message ?: e.javaClass.simpleName))
        }
    }

    private fun shut() {
        try { session?.close() } catch (e: Exception) {}
        session = null
        try { camera?.close() } catch (e: Exception) {}
        camera = null
        try { reader?.close() } catch (e: Exception) {}
        reader = null
        try { thread?.quitSafely() } catch (e: Exception) {}
        thread = null
        handler = null
    }

    /** Closes with a sentence the note or to-do page can show. */
    private fun fail(why: String) {
        if (closed) return
        closed = true
        Log.w("LocalChat", "camera: $why")
        setResult(RESULT_CANCELED, android.content.Intent().putExtra("error", why))
        finish()
    }

    private fun area(s: Size): Long = s.width.toLong() * s.height.toLong()

    private fun open() {
        if (camera != null || closed) return
        try {
            if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                fail("Local Chat is not allowed to use the camera. Allow it in the phone's settings for Local Chat.")
                return
            }
            val mgr = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            var id: String? = null
            for (c in mgr.cameraIdList) {
                if (mgr.getCameraCharacteristics(c).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK) {
                    id = c
                    break
                }
            }
            if (id == null && mgr.cameraIdList.isNotEmpty()) id = mgr.cameraIdList[0]
            if (id == null) {
                fail("This device has no camera.")
                return
            }
            val ch = mgr.getCameraCharacteristics(id)
            sensorTurn = ch.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            val map = ch.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            if (map == null) {
                fail("The camera did not say what it can do.")
                return
            }
            val stills = map.getOutputSizes(ImageFormat.JPEG) ?: emptyArray()
            if (stills.isEmpty()) {
                fail("The camera cannot take a JPEG.")
                return
            }
            var still = stills[0]
            for (s in stills) if (area(s) > area(still)) still = s
            val shape = still.width.toDouble() / still.height.toDouble()

            // The live picture: the largest size no bigger than 1920 x 1080 whose shape is nearest the photo's.
            val lives = map.getOutputSizes(SurfaceTexture::class.java) ?: emptyArray()
            var best: Size? = null
            var bestOff = Double.MAX_VALUE
            for (s in lives) {
                if (s.width > 1920 || s.height > 1080) continue
                val off = Math.abs(s.width.toDouble() / s.height.toDouble() - shape)
                if (best == null || off < bestOff - 0.01 || (Math.abs(off - bestOff) <= 0.01 && area(s) > area(best))) {
                    best = s
                    bestOff = off
                }
            }
            if (best != null) preview = best
            fit()

            val r = ImageReader.newInstance(still.width, still.height, ImageFormat.JPEG, 2)
            r.setOnImageAvailableListener({ from ->
                var ok = false
                try {
                    val img = from.acquireNextImage()
                    if (img != null) {
                        try {
                            val buf = img.planes[0].buffer
                            val bytes = ByteArray(buf.remaining())
                            buf.get(bytes)
                            out?.parentFile?.mkdirs()
                            out?.writeBytes(bytes)
                            ok = bytes.isNotEmpty()
                        } finally {
                            img.close()
                        }
                    }
                } catch (e: Exception) {
                    ok = false
                }
                runOnUiThread {
                    if (saved) return@runOnUiThread
                    if (ok) {
                        saved = true
                        done("full photo")
                    } else {
                        keepLive("it could not be written")
                    }
                }
            }, handler)
            reader = r

            mgr.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(device: CameraDevice) {
                    camera = device
                    startLive()
                }

                override fun onDisconnected(device: CameraDevice) {
                    device.close()
                    camera = null
                }

                override fun onError(device: CameraDevice, error: Int) {
                    device.close()
                    camera = null
                    runOnUiThread { fail("The camera could not be opened (error $error).") }
                }
            }, handler)
        } catch (e: Exception) {
            fail("The camera could not be opened: " + (e.message ?: e.javaClass.simpleName))
        }
    }

    /** Sizes the live picture so it is not stretched: the sensor's picture lies on its side on an upright phone. */
    private fun fit() {
        runOnUiThread {
            val w = (texture.parent as? FrameLayout)?.width ?: 0
            val h = (texture.parent as? FrameLayout)?.height ?: 0
            if (w <= 0 || h <= 0 || preview.height <= 0) return@runOnUiThread
            var vw = w
            var vh = (w.toLong() * preview.width / preview.height).toInt()
            if (vh > h) {
                vh = h
                vw = (h.toLong() * preview.height / preview.width).toInt()
            }
            texture.layoutParams = FrameLayout.LayoutParams(vw, vh, Gravity.CENTER)
        }
    }

    private fun startLive() {
        val device = camera ?: return
        val r = reader ?: return
        try {
            val st = texture.surfaceTexture
            if (st == null) {
                runOnUiThread { fail("The screen was not ready for the camera.") }
                return
            }
            st.setDefaultBufferSize(preview.width, preview.height)
            val surface = Surface(st)
            @Suppress("DEPRECATION")
            device.createCaptureSession(listOf(surface, r.surface), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) {
                    session = s
                    try {
                        val req = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                        req.addTarget(surface)
                        req.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                        s.setRepeatingRequest(req.build(), null, handler)
                        say("live picture running, " + preview.width + "x" + preview.height + ", photo " + r.width + "x" + r.height)
                        runOnUiThread { shutter.isEnabled = true }
                    } catch (e: Exception) {
                        runOnUiThread { fail("The camera's live picture could not start.") }
                    }
                }

                override fun onConfigureFailed(s: CameraCaptureSession) {
                    runOnUiThread { fail("The camera could not be set up.") }
                }
            }, handler)
        } catch (e: Exception) {
            runOnUiThread { fail("The camera could not be set up: " + (e.message ?: e.javaClass.simpleName)) }
        }
    }

    private fun shoot() {
        val device = camera ?: return
        val s = session ?: return
        val r = reader ?: return
        if (taking) return
        taking = true
        shutter.isEnabled = false
        note.text = "Taking the photo..."
        try {
            val req = device.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE)
            req.addTarget(r.surface)
            req.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
            req.set(CaptureRequest.JPEG_ORIENTATION, sensorTurn)
            req.set(CaptureRequest.JPEG_QUALITY, 92.toByte())
            say("shutter pressed")
            s.capture(req.build(), object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(cs: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                    say("camera reports the photo taken")
                }

                override fun onCaptureFailed(cs: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure) {
                    runOnUiThread { keepLive("the camera refused, reason " + failure.reason) }
                }
            }, handler)
            // A camera that neither delivers nor refuses would leave this screen stuck.
            ui.postDelayed({ keepLive("nothing came in 8 seconds") }, 8000)
        } catch (e: Exception) {
            keepLive("the request failed: " + (e.message ?: e.javaClass.simpleName))
        }
    }
}
