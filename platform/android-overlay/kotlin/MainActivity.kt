package com.tosh.local_chat

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// Kotlin trap (see mBeeper): never call .reversed(), .removeFirst(),
// .removeLast(), .getFirst() or .getLast() on a List here. They bind to
// Java 21 List methods that older Android does not have and crash at run time.
class MainActivity : FlutterActivity() {
    // ---- one photo for a message (the same way Action Desk takes one) ----
    private var photoAnswer: MethodChannel.Result? = null
    private var photoFile: File? = null
    private var ownCameraUp = false

    companion object {
        private const val TAKE_PHOTO = 4107
        private const val OWN_PHOTO = 4108
        private const val ASK_CAMERA = 4109
    }

    /**
     * One photo into the app's cache. The device's own camera app is asked first; when there is none
     * that answers (the Mudita), or it cannot be started, the built-in camera (CameraActivity) takes it.
     * The camera permission is asked for first: once an app names that permission, Android refuses the
     * camera app too until it is given.
     */
    private fun takePhoto(result: MethodChannel.Result) {
        photoAnswer?.success(null)
        photoAnswer = result
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), ASK_CAMERA)
            return
        }
        openCamera()
    }

    private fun openCamera() {
        val result = photoAnswer ?: return
        val file: File
        try {
            val dir = File(cacheDir, "camera")
            dir.mkdirs()
            file = File(dir, "photo_" + System.currentTimeMillis() + ".jpg")
            photoFile = file
        } catch (e: Exception) {
            photoAnswer = null
            photoFile = null
            result.error("CAMERA", "The photo had nowhere to go.", null)
            return
        }
        try {
            val shoot = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
            val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
            shoot.putExtra(MediaStore.EXTRA_OUTPUT, uri)
            shoot.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            startActivityForResult(shoot, TAKE_PHOTO)
            return
        } catch (e: Exception) {
            android.util.Log.w("LocalChat", "no camera app took the request: using the built-in camera")
        }
        try {
            val own = Intent(this, CameraActivity::class.java)
            own.putExtra("path", file.absolutePath)
            ownCameraUp = true
            startActivityForResult(own, OWN_PHOTO)
        } catch (e: Exception) {
            ownCameraUp = false
            photoAnswer = null
            photoFile = null
            result.error("CAMERA", "The camera could not be opened.", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == TAKE_PHOTO && ownCameraUp) {
            // On the Mudita, when no camera app exists Android still answers the failed request with
            // "cancelled". The built-in camera is up by then and owns the answer.
            return
        }
        if (requestCode == TAKE_PHOTO || requestCode == OWN_PHOTO) {
            if (requestCode == OWN_PHOTO) ownCameraUp = false
            val answer = photoAnswer
            photoAnswer = null
            val file = photoFile
            photoFile = null
            val good = resultCode == RESULT_OK && file != null && file.exists() && file.length() > 0
            if (good) {
                answer?.success(file!!.absolutePath)
            } else {
                file?.delete()
                val why = data?.getStringExtra("error") ?: ""
                if (why.isNotEmpty()) answer?.error("CAMERA", why, null) else answer?.success(null)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == ASK_CAMERA) {
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                openCamera()
            } else {
                val answer = photoAnswer
                photoAnswer = null
                answer?.error("CAMERA", "Local Chat is not allowed to use the camera. Allow it in the phone's settings for Local Chat.", null)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.tosh.local_chat/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // What the device is, so a Mudita Kompakt starts in the E-ink look.
                    "maker" -> result.success("${Build.MANUFACTURER} ${Build.BRAND} ${Build.MODEL}")
                    "camera" -> takePhoto(result)
                    // A link in an answer, opened in the browser. Dart lets only http and https through.
                    "browse" -> {
                        try {
                            val i = Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")))
                            i.addCategory(Intent.CATEGORY_BROWSABLE)
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // In-app updater: Dart downloads the APK from the NAS into
        // cacheDir/updates and this hands it to the system installer.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.tosh.local_chat/updater")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()
                    )
                    "openInstallSettings" -> {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SETTINGS_FAILED", e.message, null)
                        }
                    }
                    "installApk" -> {
                        try {
                            val path = call.argument<String>("path") ?: throw IllegalArgumentException("path")
                            val uri = FileProvider.getUriForFile(this, "$packageName.updates", File(path))
                            val i = Intent(Intent.ACTION_VIEW)
                            i.setDataAndType(uri, "application/vnd.android.package-archive")
                            i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("INSTALL_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
