package io.github.crashedsystem.agent_bridge.phone.background

import android.annotation.SuppressLint
import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.KeyguardManager
import android.app.PendingIntent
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
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import java.io.ByteArrayOutputStream
import java.lang.reflect.Field
import java.lang.reflect.Method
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
 * Swipe step geometry ported from `dsh-Go`'s `SwipeGeometry.kt`.
 */
object SwipeGeometry {
    fun steps(durationMs: Long): Int = (durationMs / 16L).toInt().coerceAtLeast(1)

    fun coordinate(start: Float, end: Float, step: Int, totalSteps: Int): Float =
        start + (end - start) * (step.toFloat() / totalSteps.toFloat())
}

/**
 * Core VirtualDisplay + ImageReader + InputManager + ActivityTaskManager engine running
 * inside the Shizuku privileged process (`shell` UID 2000 or `root` UID 0).
 *
 * Ported from `ccch1mneyyy/dsh-Go`'s `PrivilegedDisplayCore`:
 * - Cached reflection handles (zero per-event reflection lookup).
 * - `PendingIntent.getActivity` launch on display context + active 120ms foreground polling (up to 4000ms).
 * - Single-RPC target verification + action + post-action tree return.
 * - Fresh `ImageReader` swap + `isMostlyBlack` readiness retry on JPEG capture.
 * - `drainDisplayTasks` before `vd.release()` so tasks never reparent to the main display.
 * - Hard rules preserved: Android 14+, 6 mandatory flags (no SECURE), IME hide, NEVER auto-retry uncertain input.
 */
@SuppressLint("BlockedPrivateApi", "DiscouragedPrivateApi", "PrivateApi")
class PrivilegedDisplayCore(
    private val context: Context,
    private val owner: String,
) : PrivilegedDisplayHost.DisplaySlot {

    companion object {
        private const val DISPLAY_IME_POLICY_HIDE = 2
        private const val INJECT_MODE_WAIT_FOR_FINISH = 2
        private const val JPEG_QUALITY = 80
        private const val LONG_PRESS_MS = 650L
        private const val TAP_HOLD_MS = 50L
        private const val KEY_HOLD_MS = 4L
        private const val LAUNCH_POLL_MS = 120L
        private const val LAUNCH_TIMEOUT_MS = 4_000L
        private const val LAUNCH_SETTLE_MS = 250L
        private const val DEFAULT_ACTION_SETTLE_MS = 180L
        private const val CAPTURE_TIMEOUT_MS = 2_500L
        private const val CAPTURE_POLL_MS = 40L
        private const val CAPTURE_BLACK_RETRY_MS = 200L
        private const val RELEASE_DRAIN_POLL_MS = 50L
        private const val RELEASE_DRAIN_TIMEOUT_MS = 1_000L
    }

    private object CoreReflect {
        val setDisplayId: Method? by lazy {
            runCatching { InputEvent::class.java.getMethod("setDisplayId", Int::class.javaPrimitiveType) }.getOrNull()
        }
        val injectInputEvent: Method? by lazy {
            runCatching {
                InputManager::class.java.getMethod(
                    "injectInputEvent",
                    InputEvent::class.java,
                    Int::class.javaPrimitiveType,
                )
            }.getOrNull()
        }
        val smGetService: Method? by lazy {
            runCatching {
                Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
            }.getOrNull()
        }
        val wmAsInterface: Method? by lazy {
            runCatching {
                Class.forName("android.view.IWindowManager\$Stub").getMethod("asInterface", IBinder::class.java)
            }.getOrNull()
        }
        val atmAsInterface: Method? by lazy {
            runCatching {
                Class.forName("android.app.IActivityTaskManager\$Stub").getMethod("asInterface", IBinder::class.java)
            }.getOrNull()
        }
        val runningTaskDisplayIdField: Field? by lazy {
            runCatching {
                ActivityManager.RunningTaskInfo::class.java.getField("displayId")
            }.getOrNull()
        }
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

    private val displayManager: DisplayManager? by lazy {
        privileged.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
    }
    private val activityManager: ActivityManager? by lazy {
        privileged.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
    }
    private val inputManager: InputManager? by lazy {
        privileged.getSystemService(Context.INPUT_SERVICE) as? InputManager
    }
    private val windowManager: Any? by lazy {
        runCatching {
            val binder = CoreReflect.smGetService?.invoke(null, "window") as? IBinder ?: return@runCatching null
            CoreReflect.wmAsInterface?.invoke(null, binder)
        }.getOrNull()
    }
    private val wmKeyguardLockedMethod: Method? by lazy {
        runCatching { windowManager?.javaClass?.getMethod("isKeyguardLocked") }.getOrNull()
    }
    private val wmSetImePolicyMethod: Method? by lazy {
        runCatching {
            windowManager?.javaClass?.getMethod(
                "setDisplayImePolicy",
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
            )
        }.getOrNull()
    }
    private val activityTaskManager: Any? by lazy {
        runCatching {
            val binder = CoreReflect.smGetService?.invoke(null, "activity_task") as? IBinder ?: return@runCatching null
            CoreReflect.atmAsInterface?.invoke(null, binder)
        }.getOrNull()
    }
    private val atmGetRootTasksMethod: Method? by lazy {
        runCatching {
            activityTaskManager?.javaClass?.getMethod("getAllRootTaskInfosOnDisplay", Int::class.javaPrimitiveType)
        }.getOrNull()
    }
    private val atmRemoveTaskMethod: Method? by lazy {
        runCatching {
            activityTaskManager?.javaClass?.getMethod("removeTask", Int::class.javaPrimitiveType)
        }.getOrNull()
    }
    private val atmMoveRootTaskMethod: Method? by lazy {
        runCatching {
            activityTaskManager?.javaClass?.getMethod(
                "moveRootTaskToDisplay",
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
            )
        }.getOrNull()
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
                putInt(Proto.KEY.WIDTH, this@PrivilegedDisplayCore.width)
                putInt(Proto.KEY.HEIGHT, this@PrivilegedDisplayCore.height)
            }
        }
        val w = width.coerceIn(360, 2400)
        val h = height.coerceIn(480, 3200)
        val dpi = densityDpi.coerceIn(160, 640)

        val flags = VirtualDisplayFlagSpec.resolveRequiredFlags()
        val dm = displayManager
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
            putInt(Proto.KEY.WIDTH, w)
            putInt(Proto.KEY.HEIGHT, h)
        }
    }

    override fun launch(pkg: String): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        if (pkg.isBlank()) throw PrivilegedFault(Proto.ERROR.INVALID_ARGUMENT, "Missing package")
        if (virtualDisplay == null) {
            create(width, height, densityDpi)
        }
        val vd = virtualDisplay
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")
        val displayId = vd.display.displayId

        // 1. Reuse existing task on this virtual display if already open (dsh-Go launchPackage pattern).
        val existing = findTaskOnDisplay(displayId, pkg)
        if (existing != null) {
            if (!existing.isFront) {
                runCatching { activityManager?.moveTaskToFront(existing.taskId, 0) }
                pollUntilForeground(displayId, pkg, LAUNCH_TIMEOUT_MS)
            }
        } else {
            val intent = privileged.packageManager.getLaunchIntentForPackage(pkg)
                ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
                ?: throw PrivilegedFault(Proto.ERROR.NOT_LAUNCHABLE, "No launch intent for $pkg")

            val options = ActivityOptions.makeBasic().apply {
                launchDisplayId = displayId
            }

            // Prefer PendingIntent on display context (dsh-Go pattern) to bypass shell startActivity checks.
            val launchedViaPending = try {
                val displayCtx = privileged.createDisplayContext(vd.display)
                val pi = PendingIntent.getActivity(
                    displayCtx,
                    displayId,
                    intent,
                    PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE,
                )
                try {
                    pi.send(privileged, 0, null, null, null, null, options.toBundle())
                    true
                } finally {
                    runCatching { pi.cancel() }
                }
            } catch (_: Throwable) {
                false
            }

            if (!launchedViaPending) {
                try {
                    privileged.startActivity(intent, options.toBundle())
                } catch (t: Throwable) {
                    throw PrivilegedFault(Proto.ERROR.NOT_LAUNCHABLE, "startActivity failed for $pkg: ${t.message}", t)
                }
            }

            pollUntilForeground(displayId, pkg, LAUNCH_TIMEOUT_MS)
        }

        lastPackage = pkg
        // Wait briefly for initial layout and read the screen directly inside OP_LAUNCH (saves a full RPC).
        SystemClock.sleep(LAUNCH_SETTLE_MS)
        val tree = readTreeWithColdStartRetry(vd.display, pkg)
        if (tree.secure) {
            return Proto.errorBundle(Proto.ERROR.SECURE_WINDOW, "Target window sets FLAG_SECURE") {
                putBoolean(Proto.KEY.SECURE, true)
                putString(Proto.KEY.FOREGROUND_PACKAGE, tree.foregroundPackage.ifBlank { pkg })
            }
        }
        buildScreenBundle(vd.display.displayId, tree, jpeg = null)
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
        buildScreenBundle(display.displayId, tree, jpeg)
    }

    override fun tap(x: Float, y: Float, longPress: Boolean, deadlineMs: Long): Bundle =
        tapWithOptions(x, y, longPress, deadlineMs, expect = null, settleMs = DEFAULT_ACTION_SETTLE_MS, skipRead = false)

    override fun tapWithOptions(
        x: Float,
        y: Float,
        longPress: Boolean,
        deadlineMs: Long,
        expect: TargetExpectation?,
        settleMs: Long,
        skipRead: Boolean,
    ): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")
        val displayId = display.displayId
        checkDeadline(deadlineMs)

        // Single-RPC pre-action target verification: no separate OP_READ round-trip!
        if (expect != null) {
            val (matched, freshTree) = treeAccess.verifyTarget(display, expect, lastPackage.ifBlank { null })
            if (freshTree.foregroundPackage.isNotBlank()) lastPackage = freshTree.foregroundPackage
            if (freshTree.secure) {
                return Proto.errorBundle(Proto.ERROR.SECURE_WINDOW, "Target window sets FLAG_SECURE") {
                    putBoolean(Proto.KEY.ACTION_ATTEMPTED, false)
                    putBoolean(Proto.KEY.SECURE, true)
                    putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
                }
            }
            if (!matched) {
                return Proto.errorBundle(
                    Proto.ERROR.TARGET_MATCH_REFUSED,
                    "화면이 변경되어 대상 요소 위치/상태가 달라졌습니다.",
                ) {
                    putBoolean(Proto.KEY.ACTION_ATTEMPTED, false)
                    attachTreeFields(this, displayId, freshTree)
                }
            }
        }

        val downTime = SystemClock.uptimeMillis()
        injectTouch(displayId, downTime, downTime, MotionEvent.ACTION_DOWN, x, y)
        val hold = if (longPress) LONG_PRESS_MS else TAP_HOLD_MS
        SystemClock.sleep(hold)
        checkDeadline(deadlineMs)
        val upTime = SystemClock.uptimeMillis()
        injectTouch(displayId, downTime, upTime, MotionEvent.ACTION_UP, x, y)

        if (skipRead) {
            return Proto.okBundle {
                putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
            }
        }
        val waitMs = settleMs.coerceIn(0L, 2_000L)
        if (waitMs > 0L) SystemClock.sleep(waitMs)
        return readScreenBundleLocked(display)
    }

    override fun scroll(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long): Bundle =
        scrollWithOptions(x1, y1, x2, y2, durationMs, settleMs = DEFAULT_ACTION_SETTLE_MS, skipRead = false)

    override fun scrollWithOptions(
        x1: Float,
        y1: Float,
        x2: Float,
        y2: Float,
        durationMs: Long,
        settleMs: Long,
        skipRead: Boolean,
    ): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")
        val displayId = display.displayId
        injectSwipe(displayId, x1, y1, x2, y2, durationMs)

        if (skipRead) {
            return Proto.okBundle {
                putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
            }
        }
        val waitMs = settleMs.coerceIn(0L, 2_000L)
        if (waitMs > 0L) SystemClock.sleep(waitMs)
        return readScreenBundleLocked(display)
    }

    override fun text(text: String, submit: Boolean): Bundle =
        textWithOptions(text, submit, expect = null, settleMs = DEFAULT_ACTION_SETTLE_MS, skipRead = false)

    override fun textWithOptions(
        text: String,
        submit: Boolean,
        expect: TargetExpectation?,
        settleMs: Long,
        skipRead: Boolean,
    ): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")

        // Single-transaction locate + focus + ACTION_SET_TEXT + readback poll + ACTION_IME_ENTER!
        val outcome = treeAccess.typeIntoTarget(
            display = display,
            text = text,
            submit = submit,
            expect = expect,
            targetPackage = lastPackage.ifBlank { null },
            skipPostRead = skipRead,
        )
        if (!outcome.ok) {
            return Proto.errorBundle(
                outcome.errorCode ?: Proto.ERROR.INPUT_REJECTED,
                outcome.errorMessage ?: "Text input failed",
            ) {
                putBoolean(Proto.KEY.ACTION_ATTEMPTED, outcome.accepted)
                putString(Proto.KEY.READBACK_TEXT, outcome.readbackText)
                outcome.refreshedTree?.let { attachTreeFields(this, display.displayId, it) }
            }
        }

        if (outcome.needsEnterKeyFallback) {
            injectKey(display.displayId, KeyEvent.KEYCODE_ENTER)
            if (!skipRead) {
                val waitMs = settleMs.coerceIn(0L, 2_000L)
                if (waitMs > 0L) SystemClock.sleep(waitMs)
                return readScreenBundleLocked(display).apply {
                    putString(Proto.KEY.READBACK_TEXT, outcome.readbackText)
                }
            }
        }

        val postTree = outcome.refreshedTree
        if (postTree != null) {
            if (postTree.foregroundPackage.isNotBlank()) lastPackage = postTree.foregroundPackage
            if (postTree.secure) {
                return Proto.errorBundle(Proto.ERROR.SECURE_WINDOW, "Target window sets FLAG_SECURE") {
                    putBoolean(Proto.KEY.SECURE, true)
                    putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
                }
            }
            return buildScreenBundle(display.displayId, postTree, jpeg = null).apply {
                putString(Proto.KEY.READBACK_TEXT, outcome.readbackText)
            }
        }

        Proto.okBundle {
            putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
            putString(Proto.KEY.READBACK_TEXT, outcome.readbackText)
        }
    }

    override fun key(keyCode: Int): Bundle = keyWithOptions(keyCode, settleMs = DEFAULT_ACTION_SETTLE_MS, skipRead = false)

    override fun keyWithOptions(keyCode: Int, settleMs: Long, skipRead: Boolean): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")
        injectKey(display.displayId, keyCode)
        if (skipRead) {
            return Proto.okBundle {
                putString(Proto.KEY.FOREGROUND_PACKAGE, lastPackage)
            }
        }
        val waitMs = settleMs.coerceIn(0L, 2_000L)
        if (waitMs > 0L) SystemClock.sleep(waitMs)
        return readScreenBundleLocked(display)
    }

    override fun coordinate(
        gesture: String,
        x: Float,
        y: Float,
        x2: Float,
        y2: Float,
        durationMs: Long,
        deadlineMs: Long,
    ): Bundle = synchronized(lock) {
        ensureAndroid14AndUnlocked()
        val display = virtualDisplay?.display
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "No active virtual display")
        val displayId = display.displayId
        checkDeadline(deadlineMs)

        if (x < 0f || x >= width.toFloat() || y < 0f || y >= height.toFloat()) {
            throw PrivilegedFault(
                Proto.ERROR.INVALID_ARGUMENT,
                "Coordinate (${x.toInt()},${y.toInt()}) outside viewport ${width}x${height}",
            )
        }

        when (gesture.lowercase()) {
            "swipe" -> {
                if (x2 < 0f || x2 >= width.toFloat() || y2 < 0f || y2 >= height.toFloat()) {
                    throw PrivilegedFault(
                        Proto.ERROR.INVALID_ARGUMENT,
                        "Swipe end (${x2.toInt()},${y2.toInt()}) outside viewport ${width}x${height}",
                    )
                }
                injectSwipe(displayId, x, y, x2, y2, durationMs)
            }
            "long" -> {
                val downTime = SystemClock.uptimeMillis()
                injectTouch(displayId, downTime, downTime, MotionEvent.ACTION_DOWN, x, y)
                SystemClock.sleep(LONG_PRESS_MS)
                checkDeadline(deadlineMs)
                injectTouch(displayId, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x, y)
            }
            else -> {
                val downTime = SystemClock.uptimeMillis()
                injectTouch(displayId, downTime, downTime, MotionEvent.ACTION_DOWN, x, y)
                SystemClock.sleep(TAP_HOLD_MS)
                checkDeadline(deadlineMs)
                injectTouch(displayId, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x, y)
            }
        }

        SystemClock.sleep(220L)
        return readScreenBundleLocked(display)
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
        treeAccess.drainPendingCleanup()
        val displayId = virtualDisplay?.display?.displayId
        var taskScopeEmpty = true
        if (displayId != null) {
            // Drain all leaf + root tasks BEFORE vd.release() so OS never reparents them onto main display.
            taskScopeEmpty = drainDisplayTasks(displayId)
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
        if (displayId != null && !taskScopeEmpty) {
            taskScopeEmpty = waitDisplayTasksEmpty(displayId)
        }
        lastPackage = ""

        Proto.okBundle {
            putBoolean(Proto.KEY.RELEASED, released)
            putBoolean(Proto.KEY.TASK_SCOPE_EMPTY, taskScopeEmpty)
        }
    }

    private fun readScreenBundleLocked(display: Display): Bundle {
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
        return buildScreenBundle(display.displayId, tree, jpeg = null)
    }

    /**
     * After cold-launching a heavy app, the first accessibility read can briefly catch a splash/empty window.
     * Re-polls briefly (up to ~1.2s) only when nodes are empty/tiny so cold starts don't return blank screens.
     */
    private fun readTreeWithColdStartRetry(display: Display, pkg: String): TreeReadResult {
        var tree = treeAccess.readDisplay(display, pkg)
        if (tree.secure || tree.nodes.size >= 4) return tree
        val deadline = SystemClock.uptimeMillis() + 1_200L
        while (SystemClock.uptimeMillis() < deadline) {
            SystemClock.sleep(160L)
            tree = treeAccess.readDisplay(display, pkg)
            if (tree.secure || tree.nodes.size >= 4) return tree
        }
        return tree
    }

    private fun attachTreeFields(bundle: Bundle, displayId: Int, tree: TreeReadResult) {
        val elements = ArrayList<Bundle>(tree.nodes.size)
        for (n in tree.nodes) elements.add(n.toBundle())
        bundle.putInt(Proto.KEY.DISPLAY_ID, displayId)
        bundle.putInt(Proto.KEY.WIDTH, width)
        bundle.putInt(Proto.KEY.HEIGHT, height)
        bundle.putString(Proto.KEY.FOREGROUND_PACKAGE, tree.foregroundPackage.ifBlank { lastPackage })
        bundle.putBoolean(Proto.KEY.SECURE, tree.secure)
        bundle.putBoolean(Proto.KEY.KEYBOARD_VISIBLE, tree.keyboardVisible)
        bundle.putBoolean(Proto.KEY.PORTRAIT, height >= width)
        bundle.putParcelableArrayList(Proto.KEY.ELEMENTS, elements)
    }

    private fun buildScreenBundle(displayId: Int, tree: TreeReadResult, jpeg: ByteArray?): Bundle =
        Proto.okBundle {
            attachTreeFields(this, displayId, tree)
            if (jpeg != null) {
                putByteArray(Proto.KEY.JPEG, jpeg)
                putInt(Proto.KEY.IMAGE_WIDTH, width)
                putInt(Proto.KEY.IMAGE_HEIGHT, height)
            }
        }

    private data class DisplayTaskMatch(val taskId: Int, val isFront: Boolean)

    @Suppress("DEPRECATION")
    private fun findTaskOnDisplay(displayId: Int, pkg: String): DisplayTaskMatch? {
        val am = activityManager ?: return null
        val field = CoreReflect.runningTaskDisplayIdField ?: return null
        val tasks = runCatching { am.getRunningTasks(50) }.getOrNull() ?: return null
        var seenOnDisplay = 0
        for (t in tasks) {
            val tidDisplay = runCatching { field.getInt(t) }.getOrNull() ?: continue
            if (tidDisplay != displayId) continue
            val topPkg = t.topActivity?.packageName
            if (topPkg == pkg) {
                return DisplayTaskMatch(taskId = t.taskId, isFront = seenOnDisplay == 0)
            }
            seenOnDisplay++
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun pollUntilForeground(displayId: Int, pkg: String, timeoutMs: Long): Boolean {
        val am = activityManager ?: return false
        val field = CoreReflect.runningTaskDisplayIdField ?: return false
        val deadline = SystemClock.uptimeMillis() + timeoutMs
        while (true) {
            val tasks = runCatching { am.getRunningTasks(50) }.getOrNull()
            if (tasks != null) {
                for (t in tasks) {
                    val tidDisplay = runCatching { field.getInt(t) }.getOrNull() ?: continue
                    if (tidDisplay == displayId) {
                        if (t.topActivity?.packageName == pkg) return true
                        break
                    }
                }
            }
            val remaining = deadline - SystemClock.uptimeMillis()
            if (remaining <= 0L) return false
            SystemClock.sleep(minOf(LAUNCH_POLL_MS, remaining))
        }
    }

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
            val wm = windowManager
            val m = wmKeyguardLockedMethod
            if (wm != null && m != null && (m.invoke(wm) as? Boolean) == true) return true
        } catch (_: Throwable) {
        }
        return try {
            val km = privileged.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            km?.isKeyguardLocked == true
        } catch (_: Throwable) {
            false
        }
    }

    private fun setImePolicyHide(displayId: Int) {
        try {
            val wm = windowManager ?: return
            wmSetImePolicyMethod?.invoke(wm, displayId, DISPLAY_IME_POLICY_HIDE)
        } catch (_: Throwable) {
            // Non-fatal per spec section 3.2
        }
    }

    private data class RootTaskEntry(val rootTaskId: Int, val childTaskIds: IntArray)

    private fun getRootTasksOnDisplay(displayId: Int): List<RootTaskEntry>? {
        val atm = activityTaskManager ?: return null
        val m = atmGetRootTasksMethod ?: return null
        return try {
            val list = m.invoke(atm, displayId) as? List<*> ?: return emptyList()
            val out = ArrayList<RootTaskEntry>(list.size)
            for (info in list) {
                if (info == null) continue
                val tid = runCatching { info.javaClass.getField("taskId").getInt(info) }.getOrDefault(-1)
                val children = runCatching { info.javaClass.getField("childTaskIds").get(info) as? IntArray }.getOrNull()
                    ?: IntArray(0)
                if (tid > 0 || children.isNotEmpty()) {
                    out.add(RootTaskEntry(tid, children))
                }
            }
            out
        } catch (_: Throwable) {
            null
        }
    }

    private fun moveTopTaskToDefaultDisplay(displayId: Int): Boolean {
        val atm = activityTaskManager ?: return false
        val move = atmMoveRootTaskMethod ?: return false
        return try {
            val entries = getRootTasksOnDisplay(displayId) ?: return false
            val topId = entries.firstOrNull()?.rootTaskId?.takeIf { it > 0 } ?: return false
            move.invoke(atm, topId, Display.DEFAULT_DISPLAY)
            true
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * Ported from `dsh-Go`'s `BackgroundDisplayRelease.drainDisplayTasks`: removes leaf child tasks
     * first, then root tasks, polling every 50ms up to 1000ms before `vd.release()`.
     */
    private fun drainDisplayTasks(displayId: Int): Boolean {
        val atm = activityTaskManager ?: return true
        val removeTask = atmRemoveTaskMethod ?: return true
        val deadline = SystemClock.uptimeMillis() + RELEASE_DRAIN_TIMEOUT_MS
        while (true) {
            val entries = getRootTasksOnDisplay(displayId) ?: return true
            if (entries.isEmpty()) return true
            for (entry in entries) {
                for (childId in entry.childTaskIds) {
                    if (childId > 0) runCatching { removeTask.invoke(atm, childId) }
                }
                if (entry.rootTaskId > 0) {
                    runCatching { removeTask.invoke(atm, entry.rootTaskId) }
                }
            }
            val remaining = deadline - SystemClock.uptimeMillis()
            if (remaining <= 0L) {
                return getRootTasksOnDisplay(displayId)?.isEmpty() ?: true
            }
            SystemClock.sleep(minOf(RELEASE_DRAIN_POLL_MS, remaining))
        }
    }

    private fun waitDisplayTasksEmpty(displayId: Int): Boolean {
        val deadline = SystemClock.uptimeMillis() + RELEASE_DRAIN_TIMEOUT_MS
        while (true) {
            val entries = getRootTasksOnDisplay(displayId) ?: return true
            if (entries.isEmpty()) return true
            val remaining = deadline - SystemClock.uptimeMillis()
            if (remaining <= 0L) return false
            SystemClock.sleep(minOf(RELEASE_DRAIN_POLL_MS, remaining))
        }
    }

    private fun injectSwipe(displayId: Int, x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long) {
        val clampedMs = durationMs.coerceIn(100L, 2_000L)
        val steps = SwipeGeometry.steps(clampedMs)
        val stepSleep = (clampedMs / steps).coerceAtLeast(1L)

        val downTime = SystemClock.uptimeMillis()
        injectTouch(displayId, downTime, downTime, MotionEvent.ACTION_DOWN, x1, y1)
        for (i in 1..steps) {
            SystemClock.sleep(stepSleep)
            if (i < steps) {
                val cx = SwipeGeometry.coordinate(x1, x2, i, steps)
                val cy = SwipeGeometry.coordinate(y1, y2, i, steps)
                injectTouch(displayId, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, cx, cy)
            }
        }
        injectTouch(displayId, downTime, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x2, y2)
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
        val down = KeyEvent(
            now,
            now,
            KeyEvent.ACTION_DOWN,
            keyCode,
            0,
            0,
            KeyCharacterMap.VIRTUAL_KEYBOARD,
            0,
            0,
            InputDevice.SOURCE_KEYBOARD,
        )
        injectInputEvent(displayId, down)
        SystemClock.sleep(KEY_HOLD_MS)
        val upNow = SystemClock.uptimeMillis()
        val up = KeyEvent(
            now,
            upNow,
            KeyEvent.ACTION_UP,
            keyCode,
            0,
            0,
            KeyCharacterMap.VIRTUAL_KEYBOARD,
            0,
            0,
            InputDevice.SOURCE_KEYBOARD,
        )
        injectInputEvent(displayId, up)
    }

    /**
     * Injects a single [InputEvent] targeting [displayId]. NEVER auto-retries on error/rejection.
     */
    private fun injectInputEvent(displayId: Int, event: InputEvent) {
        val setDisplayId = CoreReflect.setDisplayId
            ?: throw PrivilegedFault(Proto.ERROR.INPUT_API_UNAVAILABLE, "InputEvent.setDisplayId unavailable")
        val im = inputManager
            ?: throw PrivilegedFault(Proto.ERROR.INPUT_API_UNAVAILABLE, "InputManager unavailable")
        val injectMethod = CoreReflect.injectInputEvent
            ?: throw PrivilegedFault(Proto.ERROR.INPUT_API_UNAVAILABLE, "InputManager.injectInputEvent unavailable")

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

    /**
     * Ported from `dsh-Go`'s `capture()` + `BackgroundFrameReadiness`:
     * swaps a fresh `ImageReader` onto the VirtualDisplay to force a fresh SurfaceFlinger frame,
     * polls up to 2.5s for a non-null frame, checks `isMostlyBlack` (retrying once after 200ms),
     * and encodes JPEG quality 80.
     */
    private fun captureJpeg(): ByteArray? {
        val vd = virtualDisplay ?: return null
        val nextReader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        val oldReader = imageReader
        try {
            vd.surface = nextReader.surface
            imageReader = nextReader
        } catch (_: Throwable) {
            nextReader.close()
            return null
        } finally {
            runCatching { oldReader?.close() }
        }

        val deadline = SystemClock.uptimeMillis() + CAPTURE_TIMEOUT_MS
        for (attempt in 0..1) {
            var acquired: Image? = null
            while (acquired == null) {
                acquired = runCatching { nextReader.acquireLatestImage() }.getOrNull()
                if (acquired != null) break
                val remaining = deadline - SystemClock.uptimeMillis()
                if (remaining <= 0L) return null
                SystemClock.sleep(minOf(CAPTURE_POLL_MS, remaining))
            }
            val image = acquired ?: return null

            var bitmap: Bitmap? = null
            var cropped: Bitmap? = null
            try {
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

                if (isMostlyBlack(outBmp) && attempt == 0) {
                    val remaining = deadline - SystemClock.uptimeMillis()
                    if (remaining > 0L) {
                        SystemClock.sleep(minOf(CAPTURE_BLACK_RETRY_MS, remaining))
                        continue
                    }
                }

                val baos = ByteArrayOutputStream()
                outBmp.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, baos)
                return baos.toByteArray()
            } catch (_: Throwable) {
                return null
            } finally {
                cropped?.recycle()
                bitmap?.recycle()
                image.close()
            }
        }
        return null
    }

    private fun isMostlyBlack(bmp: Bitmap): Boolean {
        val w = bmp.width
        val h = bmp.height
        if (w <= 0 || h <= 0) return true
        val stepX = max(1, w / 24)
        val stepY = max(1, h / 48)
        var total = 0
        var dark = 0
        var y = 0
        while (y < h) {
            var x = 0
            while (x < w) {
                val px = bmp.getPixel(x, y)
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF
                val luma = (30 * r + 59 * g + 11 * b) / 100
                if (luma < 12) dark++
                total++
                x += stepX
            }
            y += stepY
        }
        return total > 0 && (dark.toDouble() / total.toDouble()) >= 0.98
    }
}
