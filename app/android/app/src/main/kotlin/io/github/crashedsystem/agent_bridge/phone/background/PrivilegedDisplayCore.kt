package io.github.crashedsystem.agent_bridge.phone.background

import android.annotation.SuppressLint
import android.app.ActivityOptions
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.hardware.input.InputManager
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Process
import android.os.SystemClock
import android.view.Display
import android.view.InputDevice
import android.view.InputEvent
import android.view.KeyEvent
import android.view.MotionEvent
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Resolves and validates the 6 mandatory VirtualDisplay flags while guaranteeing that
 * `VIRTUAL_DISPLAY_FLAG_SECURE` is NEVER requested.
 */
@SuppressLint("BlockedPrivateApi", "DiscouragedPrivateApi", "PrivateApi")
object VirtualDisplayFlagSpec {
    val REQUIRED_FLAG_NAMES: List<String> = listOf(
        "VIRTUAL_DISPLAY_FLAG_PUBLIC",
        "VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY",
        "VIRTUAL_DISPLAY_FLAG_SUPPORTS_TOUCH",
        "VIRTUAL_DISPLAY_FLAG_TRUSTED",
        "VIRTUAL_DISPLAY_FLAG_OWN_FOCUS",
        "VIRTUAL_DISPLAY_FLAG_STEAL_TOP_FOCUS_DISABLED",
    )

    const val FORBIDDEN_SECURE_FLAG_NAME: String = "VIRTUAL_DISPLAY_FLAG_SECURE"

    /**
     * Resolves all 6 required flags via [resolver]. Throws [PrivilegedFault]
     * (`displayUnsupported`) if ANY flag cannot be resolved or resolves to 0.
     * Explicitly strips `VIRTUAL_DISPLAY_FLAG_SECURE` if present.
     */
    fun resolveRequiredFlags(
        resolver: (String) -> Int? = { reflectDisplayManagerFlag(it) },
    ): Int {
        var combined = 0
        for (name in REQUIRED_FLAG_NAMES) {
            val v = resolver(name)
            if (v == null || v == 0) {
                throw PrivilegedFault(
                    Proto.ERROR.DISPLAY_UNSUPPORTED,
                    "Required VirtualDisplay flag unavailable: $name",
                )
            }
            combined = combined or v
        }
        val secureFlag = resolver(FORBIDDEN_SECURE_FLAG_NAME) ?: 0
        if (secureFlag != 0) {
            combined = combined and secureFlag.inv()
        }
        return combined
    }

    private fun reflectDisplayManagerFlag(fieldName: String): Int? = try {
        val field = DisplayManager::class.java.getDeclaredField(fieldName)
        field.isAccessible = true
        field.getInt(null)
    } catch (_: Throwable) {
        null
    }
}

/**
 * Core VirtualDisplay + ImageReader + InputManager + ActivityTaskManager engine running
 * inside the Shizuku privileged process (`shell` UID 2000 or `root` UID 0).
 *
 * Hard rules enforced:
 * - Android 14+ (API 34+) and all 6 required focus-isolation flags verified via reflection.
 * - `VIRTUAL_DISPLAY_FLAG_SECURE` is never requested.
 * - `setDisplayImePolicy(displayId, DISPLAY_IME_POLICY_HIDE)` isolates virtual keyboard.
 * - Input injection NEVER auto-retries on rejection or timeout.
 * - `release()` removes all tasks on the virtual display, releases `VirtualDisplay`, and closes `ImageReader`.
 */
@SuppressLint("BlockedPrivateApi", "DiscouragedPrivateApi", "PrivateApi")
class PrivilegedDisplayCore(
    private val context: Context,
    private val owner: String,
) : PrivilegedDisplayHost.DisplaySlot {

    companion object {
        private const val DISPLAY_IME_POLICY_HIDE = 2
        private const val INJECT_MODE_WAIT_FOR_FINISH = 2
        private const val JPEG_QUALITY = 72
        private const val SWIPE_STEP_MS = 12L
        private const val LONG_PRESS_MS = 650L
        private const val TAP_HOLD_MS = 40L
    }

    private val privileged: Context by lazy {
        if (Process.myUid() == Process.SHELL_UID) {
            try {
                context.createPackageContext("com.android.shell", Context.CONTEXT_IGNORE_SECURITY)
            } catch (_: Throwable) {
                context
            }
        } else {
            context
        }
    }

    private val treeAccess: PrivilegedTreeAccess by lazy { PrivilegedTreeAccess(privileged) }
    private val lock = Any()

    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var width: Int = Proto.DEFAULT_PORTRAIT_WIDTH
    private var height: Int = Proto.DEFAULT_PORTRAIT_HEIGHT
    private var densityDpi: Int = Proto.DEFAULT_DENSITY_DPI
    private var lastPackage: String = ""

    override fun create(width: Int, height: Int, densityDpi: Int): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val vd = virtualDisplay
        if (vd != null && imageReader != null) {
            return Proto.okBundle {
                putInt(Proto.KEY.DISPLAY_ID, vd.display.displayId)
            }
        }
        val w = width.coerceIn(360, 2400)
        val h = height.coerceIn(480, 3200)
        val dpi = densityDpi.coerceIn(160, 640)

        val flags = VirtualDisplayFlagSpec.resolveRequiredFlags()
        val dm = privileged.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "DisplayManager unavailable")

        val reader = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
        val created = try {
            dm.createVirtualDisplay(
                "agent-bridge-bg-${owner.take(12)}",
                w,
                h,
                dpi,
                reader.surface,
                flags,
            )
        } catch (t: Throwable) {
            reader.close()
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "createVirtualDisplay failed: ${t.message}", t)
        }
        if (created == null) {
            reader.close()
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "createVirtualDisplay returned null")
        }

        this.width = w
        this.height = h
        this.densityDpi = dpi
        this.imageReader = reader
        this.virtualDisplay = created

        val displayId = created.display.displayId
        setImePolicyHide(displayId)

        Proto.okBundle {
            putInt(Proto.KEY.DISPLAY_ID, displayId)
        }
    }

    override fun launch(pkg: String): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        if (pkg.isBlank()) throw PrivilegedFault(Proto.ERROR.INVALID_ARGUMENT, "Missing package")
        if (virtualDisplay == null) {
            create(width, height, densityDpi)
        }
        val displayId = virtualDisplay?.display?.displayId
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")

        val intent = privileged.packageManager.getLaunchIntentForPackage(pkg)
            ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ?: throw PrivilegedFault(Proto.ERROR.NOT_LAUNCHABLE, "No launch intent for $pkg")

        val options = ActivityOptions.makeBasic().apply {
            launchDisplayId = displayId
        }
        try {
            privileged.startActivity(intent, options.toBundle())
        } catch (t: Throwable) {
            throw PrivilegedFault(Proto.ERROR.NOT_LAUNCHABLE, "startActivity failed for $pkg: ${t.message}", t)
        }
        lastPackage = pkg

        Proto.okBundle {
            putInt(Proto.KEY.DISPLAY_ID, displayId)
            putString(Proto.KEY.FOREGROUND_PACKAGE, pkg)
        }
    }

    override fun read(includeImage: Boolean): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")

        val tree = treeAccess.readDisplay(display, lastPackage.ifBlank { null })
        if (tree.foregroundPackage.isNotBlank()) {
            lastPackage = tree.foregroundPackage
        }
        if (tree.secure) {
            return Proto.errorBundle(Proto.ERROR.SECURE_WINDOW, "Target window sets FLAG_SECURE") {
                putBoolean(Proto.KEY.SECURE, true)
                putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
            }
        }

        val jpeg = if (includeImage) captureJpeg() else null
        val elements = ArrayList<Bundle>(tree.nodes.size)
        for (n in tree.nodes) elements.add(n.toBundle())

        Proto.okBundle {
            putInt(Proto.KEY.DISPLAY_ID, display.displayId)
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
            putBoolean(Proto.KEY.SECURE, false)
            putBoolean(Proto.KEY.KEYBOARD_VISIBLE, tree.keyboardVisible)
            putBoolean(Proto.KEY.PORTRAIT, height >= width)
            putParcelableArrayList(Proto.KEY.ELEMENTS, elements)
            if (jpeg != null) putByteArray(Proto.KEY.JPEG, jpeg)
        }
    }

    override fun tap(x: Float, y: Float, longPress: Boolean, deadlineMs: Long): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val displayId = requireDisplayId()
        checkDeadline(deadlineMs)

        val downTime = SystemClock.uptimeMillis()
        injectTouch(displayId, downTime, downTime, MotionEvent.ACTION_DOWN, x, y)
        val hold = if (longPress) LONG_PRESS_MS else TAP_HOLD_MS
        SystemClock.sleep(hold)
        checkDeadline(deadlineMs)
        val upTime = SystemClock.uptimeMillis()
        injectTouch(displayId, downTime, upTime, MotionEvent.ACTION_UP, x, y)

        Proto.okBundle {
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
        }
    }

    override fun scroll(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val displayId = requireDisplayId()
        val clampedMs = durationMs.coerceIn(100L, 2_000L)
        val steps = max(2, (clampedMs / SWIPE_STEP_MS).toInt())

        val downTime = SystemClock.uptimeMillis()
        injectTouch(displayId, downTime, downTime, MotionEvent.ACTION_DOWN, x1, y1)
        for (i in 1..steps) {
            SystemClock.sleep(SWIPE_STEP_MS)
            val frac = i.toFloat() / steps.toFloat()
            val cx = x1 + (x2 - x1) * frac
            val cy = y1 + (y2 - y1) * frac
            injectTouch(displayId, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, cx, cy)
        }
        injectTouch(displayId, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x2, y2)

        Proto.okBundle {
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
        }
    }

    override fun text(text: String, submit: Boolean): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")

        val setOk = treeAccess.setFocusedText(display, text, lastPackage.ifBlank { null })
        if (!setOk) {
            throw PrivilegedFault(Proto.ERROR.INPUT_REJECTED, "No focused editable node on display ${display.displayId}")
        }
        if (submit) {
            injectKey(display.displayId, KeyEvent.KEYCODE_ENTER)
        }

        Proto.okBundle {
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
        }
    }

    override fun key(keyCode: Int): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val displayId = requireDisplayId()
        injectKey(displayId, keyCode)
        Proto.okBundle {
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
        }
    }

    override fun handoffToMain(): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val displayId = virtualDisplay?.display?.displayId
        var moved = false
        if (displayId != null) {
            moved = moveTopTaskToDefaultDisplay(displayId)
        }
        if (!moved && lastPackage.isNotBlank()) {
            val intent = privileged.packageManager.getLaunchIntentForPackage(lastPackage)
                ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (intent != null) {
                val options = ActivityOptions.makeBasic().apply {
                    launchDisplayId = Display.DEFAULT_DISPLAY
                }
                privileged.startActivity(intent, options.toBundle())
                moved = true
            }
        }
        Proto.okBundle {
            putBoolean("moved", moved)
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
        }
    }

    override fun release(): Bundle = synchronized(lock) {
        val displayId = virtualDisplay?.display?.displayId
        var taskScopeEmpty = true
        if (displayId != null) {
            taskScopeEmpty = removeAllTasksOnDisplay(displayId)
        }
        var released = true
        try {
            virtualDisplay?.release()
        } catch (_: Throwable) {
            released = false
        } finally {
            virtualDisplay = null
        }
        try {
            imageReader?.close()
        } catch (_: Throwable) {
        } finally {
            imageReader = null
        }
        lastPackage = ""

        Proto.okBundle {
            putBoolean(Proto.KEY.RELEASED, released)
            putBoolean(Proto.KEY.TASK_SCOPE_EMPTY, taskScopeEmpty)
        }
    }

    private fun requireDisplayId(): Int = virtualDisplay?.display?.displayId
        ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")

    private fun checkDeadline(deadlineMs: Long) {
        if (deadlineMs > 0L && System.currentTimeMillis() > deadlineMs) {
            throw PrivilegedFault(Proto.ERROR.INPUT_REJECTED, "Input deadline expired (no auto-retry)")
        }
    }

    private fun ensureAndroid14AndUnlocked() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "Android 14+ required")
        }
        if (isKeyguardLocked()) {
            throw PrivilegedFault(Proto.ERROR.DEVICE_LOCKED, "Device is locked")
        }
    }

    private fun isKeyguardLocked(): Boolean {
        try {
            val wm = getWindowManagerService()
            if (wm != null) {
                val m = wm.javaClass.getMethod("isKeyguardLocked")
                if ((m.invoke(wm) as? Boolean) == true) return true
            }
        } catch (_: Throwable) {
        }
        return try {
            val km = privileged.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            km?.isKeyguardLocked == true
        } catch (_: Throwable) {
            false
        }
    }

    private fun getWindowManagerService(): Any? = try {
        val sm = Class.forName("android.os.ServiceManager")
        val binder = sm.getMethod("getService", String::class.java).invoke(null, "window") as? IBinder
            ?: return null
        val stub = Class.forName("android.view.IWindowManager\$Stub")
        stub.getMethod("asInterface", IBinder::class.java).invoke(null, binder)
    } catch (_: Throwable) {
        null
    }

    private fun setImePolicyHide(displayId: Int) {
        try {
            val wm = getWindowManagerService() ?: return
            val m = wm.javaClass.getMethod("setDisplayImePolicy", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType)
            m.invoke(wm, displayId, DISPLAY_IME_POLICY_HIDE)
        } catch (_: Throwable) {
            // Non-fatal per spec section 3.2
        }
    }

    private fun getActivityTaskManagerService(): Any? = try {
        val sm = Class.forName("android.os.ServiceManager")
        val binder = sm.getMethod("getService", String::class.java).invoke(null, "activity_task") as? IBinder
            ?: return null
        val stub = Class.forName("android.app.IActivityTaskManager\$Stub")
        stub.getMethod("asInterface", IBinder::class.java).invoke(null, binder)
    } catch (_: Throwable) {
        null
    }

    private fun getRootTaskIdsOnDisplay(atm: Any, displayId: Int): List<Int> {
        val m = atm.javaClass.getMethod("getAllRootTaskInfosOnDisplay", Int::class.javaPrimitiveType)
        val list = m.invoke(atm, displayId) as? List<*> ?: return emptyList()
        val ids = ArrayList<Int>(list.size)
        for (info in list) {
            if (info == null) continue
            try {
                val taskIdField = info.javaClass.getField("taskId")
                val tid = taskIdField.getInt(info)
                if (tid > 0) ids.add(tid)
            } catch (_: Throwable) {
            }
        }
        return ids
    }

    private fun moveTopTaskToDefaultDisplay(displayId: Int): Boolean {
        val atm = getActivityTaskManagerService() ?: return false
        return try {
            val ids = getRootTaskIdsOnDisplay(atm, displayId)
            val topId = ids.firstOrNull() ?: return false
            val move = atm.javaClass.getMethod(
                "moveRootTaskToDisplay",
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
            )
            move.invoke(atm, topId, Display.DEFAULT_DISPLAY)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun removeAllTasksOnDisplay(displayId: Int): Boolean {
        val atm = getActivityTaskManagerService() ?: return true
        return try {
            val ids = getRootTaskIdsOnDisplay(atm, displayId)
            val removeTask = atm.javaClass.getMethod("removeTask", Int::class.javaPrimitiveType)
            var allRemoved = true
            for (tid in ids) {
                val ok = (removeTask.invoke(atm, tid) as? Boolean) ?: false
                if (!ok) allRemoved = false
            }
            allRemoved
        } catch (_: Throwable) {
            false
        }
    }

    private fun injectTouch(displayId: Int, downTime: Long, eventTime: Long, action: Int, x: Float, y: Float) {
        val event = MotionEvent.obtain(downTime, eventTime, action, x, y, 0)
        try {
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            injectInputEvent(displayId, event)
        } finally {
            event.recycle()
        }
    }

    private fun injectKey(displayId: Int, keyCode: Int) {
        val now = SystemClock.uptimeMillis()
        val down = KeyEvent(now, now, KeyEvent.ACTION_DOWN, keyCode, 0, 0, -1, 0, 0, InputDevice.SOURCE_KEYBOARD)
        val up = KeyEvent(now, now + 20L, KeyEvent.ACTION_UP, keyCode, 0, 0, -1, 0, 0, InputDevice.SOURCE_KEYBOARD)
        injectInputEvent(displayId, down)
        injectInputEvent(displayId, up)
    }

    /**
     * Injects a single [InputEvent] targeting [displayId]. NEVER auto-retries on error/rejection.
     */
    private fun injectInputEvent(displayId: Int, event: InputEvent) {
        val setDisplayId = try {
            InputEvent::class.java.getMethod("setDisplayId", Int::class.javaPrimitiveType)
        } catch (t: Throwable) {
            throw PrivilegedFault(Proto.ERROR.INPUT_API_UNAVAILABLE, "InputEvent.setDisplayId unavailable", t)
        }
        val im = privileged.getSystemService(Context.INPUT_SERVICE) as? InputManager
            ?: throw PrivilegedFault(Proto.ERROR.INPUT_API_UNAVAILABLE, "InputManager unavailable")
        val injectMethod = try {
            InputManager::class.java.getMethod(
                "injectInputEvent",
                InputEvent::class.java,
                Int::class.javaPrimitiveType,
            )
        } catch (t: Throwable) {
            throw PrivilegedFault(Proto.ERROR.INPUT_API_UNAVAILABLE, "InputManager.injectInputEvent unavailable", t)
        }

        try {
            setDisplayId.invoke(event, displayId)
            val ok = (injectMethod.invoke(im, event, INJECT_MODE_WAIT_FOR_FINISH) as? Boolean) == true
            if (!ok) {
                throw PrivilegedFault(Proto.ERROR.INPUT_REJECTED, "InputManager rejected event on display $displayId")
            }
        } catch (fault: PrivilegedFault) {
            throw fault
        } catch (t: Throwable) {
            throw PrivilegedFault(Proto.ERROR.INPUT_REJECTED, "injectInputEvent failed: ${t.message}", t)
        }
    }

    private fun captureJpeg(): ByteArray? {
        val reader = imageReader ?: return null
        val image: Image = reader.acquireLatestImage() ?: return null
        var bitmap: Bitmap? = null
        var cropped: Bitmap? = null
        return try {
            val plane = image.planes[0]
            val buffer = plane.buffer
            val pixelStride = plane.pixelStride
            val rowStride = plane.rowStride
            val rowPadding = rowStride - pixelStride * image.width
            val paddedWidth = image.width + (rowPadding.toFloat() / pixelStride.toFloat()).roundToInt()

            bitmap = Bitmap.createBitmap(paddedWidth, image.height, Bitmap.Config.ARGB_8888)
            bitmap.copyPixelsFromBuffer(buffer)
            val outBmp = if (paddedWidth != image.width) {
                cropped = Bitmap.createBitmap(bitmap, 0, 0, image.width, image.height)
                cropped
            } else {
                bitmap
            }
            val baos = ByteArrayOutputStream()
            outBmp.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, baos)
            baos.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            cropped?.recycle()
            bitmap?.recycle()
            image.close()
        }
    }
}
