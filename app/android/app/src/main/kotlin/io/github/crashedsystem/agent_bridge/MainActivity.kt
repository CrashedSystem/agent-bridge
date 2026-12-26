package io.github.crashedsystem.agent_bridge

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "io.github.crashedsystem.agent_bridge/platform"
        private const val UI_PREFS = "agent_bridge_ui_prefs"
        private const val REQ_PICK_FILE = 4102
        private const val MAX_PICK_BYTES = 12 * 1024 * 1024
    }

    private var pendingPickResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasAllFilesAccess" -> {
                    val ok = if (Build.VERSION.SDK_INT < 30) true else Environment.isExternalStorageManager()
                    result.success(ok)
                }
                "openAllFilesSettings" -> {
                    try {
                        val intent = if (Build.VERSION.SDK_INT >= 30) {
                            Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                                data = Uri.parse("package:$packageName")
                            }
                        } else {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                            }
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Throwable) {
                        try {
                            startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                            result.success(true)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                }
                "isTermuxInstalled" -> {
                    val installed = try {
                        packageManager.getLaunchIntentForPackage("com.termux") != null
                    } catch (_: Throwable) {
                        false
                    }
                    result.success(installed)
                }
                "launchTermux" -> {
                    val intent = packageManager.getLaunchIntentForPackage("com.termux")
                    if (intent != null) {
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "pickAttachment" -> {
                    val mime = call.argument<String>("mime") ?: "*/*"
                    pendingPickResult?.success(null)
                    pendingPickResult = result
                    try {
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mime
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_FILE)
                    } catch (t: Throwable) {
                        pendingPickResult = null
                        result.error("pick_failed", t.message, null)
                    }
                }
                "readCredentials" -> {
                    val json = SecureStore.readSecret(this, "credentials")
                    result.success(json)
                }
                "saveCredentials" -> {
                    val json = call.argument<String>("json") ?: ""
                    SecureStore.writeSecret(this, "credentials", json)
                    result.success(true)
                }
                "clearCredentials" -> {
                    SecureStore.clearSecrets(this)
                    result.success(true)
                }
                "readPrefs" -> {
                    val json = getSharedPreferences(UI_PREFS, Context.MODE_PRIVATE).getString("ui", null)
                    result.success(json)
                }
                "savePrefs" -> {
                    val json = call.argument<String>("json") ?: "{}"
                    getSharedPreferences(UI_PREFS, Context.MODE_PRIVATE).edit().putString("ui", json).apply()
                    result.success(true)
                }
                "startKeepAlive" -> {
                    val title = call.argument<String>("title") ?: "Agent Bridge"
                    val text = call.argument<String>("text") ?: "Agent turn running"
                    AgentForegroundService.start(this, title, text)
                    result.success(true)
                }
                "stopKeepAlive" -> {
                    AgentForegroundService.stop(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Overrides FlutterActivity result forwarding for lightweight native document picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_FILE) return
        val cb = pendingPickResult ?: return
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            cb.success(null)
            return
        }
        val uri = data.data!!
        Thread {
            try {
                val cr = contentResolver
                val mime = cr.getType(uri) ?: "application/octet-stream"
                var name = "attachment"
                cr.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) name = c.getString(idx) ?: name
                    }
                }
                val out = ByteArrayOutputStream()
                cr.openInputStream(uri)?.use { ins ->
                    val buf = ByteArray(16384)
                    var total = 0
                    while (true) {
                        val n = ins.read(buf)
                        if (n <= 0) break
                        total += n
                        if (total > MAX_PICK_BYTES) throw IllegalStateException("File exceeds 12 MB limit")
                        out.write(buf, 0, n)
                    }
                }
                val b64 = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
                runOnUiThread {
                    cb.success(mapOf("name" to name, "mimeType" to mime, "size" to out.size(), "base64" to b64))
                }
            } catch (t: Throwable) {
                runOnUiThread { cb.error("read_failed", t.message, null) }
            }
        }.start()
    }
}
