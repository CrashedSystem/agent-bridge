package io.github.crashedsystem.agent_bridge.phone.background

import android.accessibilityservice.AccessibilityServiceInfo
import android.annotation.SuppressLint
import android.app.UiAutomation
import android.content.Context
import android.graphics.Rect
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.util.SparseArray
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import java.lang.reflect.Constructor
import java.lang.reflect.Field
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.util.concurrent.locks.ReentrantLock
import kotlin.math.abs

/**
 * Scroll capability bitmask matching `dsh-Go`'s `UiTree.Scroll`.
 */
object ScrollFlags {
    const val FORWARD = 1
    const val BACKWARD = 2
    const val UP = 4
    const val DOWN = 8
    const val LEFT = 16
    const val RIGHT = 32
}

/**
 * Immutable snapshot of a single UI node copied out of a short-lived [UiAutomation] transaction.
 * Carries full metadata needed by `dsh-Go`-grade [ScreenFormat] (scroll directions, heading,
 * selected, stateDescription, showingHintText, rangeInfo, windowTitle).
 */
data class RawUiNode(
    val windowId: Int,
    val className: String,
    val viewId: String,
    val text: String,
    val contentDescription: String,
    val hintText: String,
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val clickable: Boolean,
    val longClickable: Boolean,
    val editable: Boolean,
    val scrollable: Boolean,
    val checkable: Boolean,
    val checked: Boolean,
    val focused: Boolean,
    val enabled: Boolean,
    val password: Boolean,
    val visibleToUser: Boolean,
    val depth: Int,
    val selected: Boolean = false,
    val heading: Boolean = false,
    val showingHintText: Boolean = false,
    val scrollFlags: Int = 0,
    val stateDescription: String = "",
    val rangeCurrent: Float = Float.NaN,
    val rangeMax: Float = Float.NaN,
    val windowTitle: String = "",
) {
    fun centerX(): Float = (left + right) / 2f
    fun centerY(): Float = (top + bottom) / 2f

    fun toBundle(): Bundle = Bundle().apply {
        putInt("windowId", windowId)
        putString("className", className)
        putString("viewId", viewId)
        putString("text", text)
        putString("contentDescription", contentDescription)
        putString("hintText", hintText)
        putInt("left", left)
        putInt("top", top)
        putInt("right", right)
        putInt("bottom", bottom)
        putBoolean("clickable", clickable)
        putBoolean("longClickable", longClickable)
        putBoolean("editable", editable)
        putBoolean("scrollable", scrollable)
        putBoolean("checkable", checkable)
        putBoolean("checked", checked)
        putBoolean("focused", focused)
        putBoolean("enabled", enabled)
        putBoolean("password", password)
        putBoolean("visibleToUser", visibleToUser)
        putInt("depth", depth)
        putBoolean("selected", selected)
        putBoolean("heading", heading)
        putBoolean("showingHintText", showingHintText)
        putInt("scrollFlags", scrollFlags)
        putString("stateDescription", stateDescription)
        putFloat("rangeCurrent", rangeCurrent)
        putFloat("rangeMax", rangeMax)
        putString("windowTitle", windowTitle)
    }

    companion object {
        fun fromBundle(b: Bundle): RawUiNode = RawUiNode(
            windowId = b.getInt("windowId", 0),
            className = b.getString("className").orEmpty(),
            viewId = b.getString("viewId").orEmpty(),
            text = b.getString("text").orEmpty(),
            contentDescription = b.getString("contentDescription").orEmpty(),
            hintText = b.getString("hintText").orEmpty(),
            left = b.getInt("left", 0),
            top = b.getInt("top", 0),
            right = b.getInt("right", 0),
            bottom = b.getInt("bottom", 0),
            clickable = b.getBoolean("clickable", false),
            longClickable = b.getBoolean("longClickable", false),
            editable = b.getBoolean("editable", false),
            scrollable = b.getBoolean("scrollable", false),
            checkable = b.getBoolean("checkable", false),
            checked = b.getBoolean("checked", false),
            focused = b.getBoolean("focused", false),
            enabled = b.getBoolean("enabled", true),
            password = b.getBoolean("password", false),
            visibleToUser = b.getBoolean("visibleToUser", true),
            depth = b.getInt("depth", 0),
            selected = b.getBoolean("selected", false),
            heading = b.getBoolean("heading", false),
            showingHintText = b.getBoolean("showingHintText", false),
            scrollFlags = b.getInt("scrollFlags", 0),
            stateDescription = b.getString("stateDescription").orEmpty(),
            rangeCurrent = b.getFloat("rangeCurrent", Float.NaN),
            rangeMax = b.getFloat("rangeMax", Float.NaN),
            windowTitle = b.getString("windowTitle").orEmpty(),
        )
    }
}

data class TreeReadResult(
    val foregroundPackage: String,
    val secure: Boolean,
    val keyboardVisible: Boolean,
    val nodes: List<RawUiNode>,
)

data class TargetExpectation(
    val windowId: Int,
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val viewId: String,
    val label: String,
) {
    fun centerX(): Float = (left + right) / 2f
    fun centerY(): Float = (top + bottom) / 2f

    fun matchesNode(node: RawUiNode): Boolean {
        if (windowId != 0 && node.windowId != windowId) return false
        if (viewId.isNotEmpty() && node.viewId.isNotEmpty() && viewId != node.viewId) return false
        val dx = abs(centerX() - node.centerX())
        val dy = abs(centerY() - node.centerY())
        if (dx > 56f || dy > 56f) return false
        if (label.isNotEmpty()) {
            val nodeText = listOf(node.text, node.contentDescription, node.hintText)
                .filter { it.isNotBlank() }
                .joinToString(" ")
            if (nodeText.isNotEmpty() &&
                !nodeText.contains(label, ignoreCase = true) &&
                !label.contains(nodeText, ignoreCase = true)
            ) {
                return false
            }
        }
        return true
    }

    fun matchesLiveNode(node: AccessibilityNodeInfo, winId: Int): Boolean {
        if (windowId != 0 && winId != windowId) return false
        val rect = Rect()
        node.getBoundsInScreen(rect)
        val cx = (rect.left + rect.right) / 2f
        val cy = (rect.top + rect.bottom) / 2f
        if (abs(centerX() - cx) > 56f || abs(centerY() - cy) > 56f) return false
        val vid = node.viewIdResourceName.orEmpty()
        if (viewId.isNotEmpty() && vid.isNotEmpty() && viewId != vid) return false
        return true
    }
}

data class TextInputOutcome(
    val ok: Boolean,
    val accepted: Boolean,
    val readbackText: String,
    val needsEnterKeyFallback: Boolean,
    val refreshedTree: TreeReadResult?,
    val errorCode: String? = null,
    val errorMessage: String? = null,
)

/**
 * Tracks a single `UiAutomation` registration across uncertain Binder RPCs, ported from
 * `dsh-Go`'s `TreeRegistration.kt`. Guarantees `unregister` is retried directly if
 * `UiAutomation.disconnect()` was already flipped to DISCONNECTED without invoking the proxy.
 */
internal class TreeRegistration(
    private val registerFn: (Any) -> Unit,
    private val unregisterFn: (Any) -> Unit,
) {
    @Volatile
    private var client: Any? = null
    @Volatile
    private var unregisterAttempts: Int = 0

    fun register(value: Any) {
        // Store before invoking Binder: remote may succeed even if the reply throws.
        client = value
        registerFn(value)
    }

    fun unregister() {
        val current = client ?: return
        unregisterAttempts++
        unregisterFn(current)
        client = null
    }

    fun close(disconnect: () -> Unit): Boolean {
        val before = unregisterAttempts
        try {
            disconnect()
        } catch (_: Throwable) {
        }
        if (client != null && unregisterAttempts == before) {
            try {
                unregister()
            } catch (_: Throwable) {
            }
        }
        return client == null
    }
}

/**
 * Peer-wide serialized short-transaction [UiAutomation] engine modeled directly on
 * `dsh-Go`'s `PrivilegedTreeAccess` + `TreeRegistration` + `TreeTransactions`.
 *
 * Key performance & reliability upgrades:
 * - All reflection lookups are cached once in [ReflectCache] (zero per-call reflection overhead).
 * - Uses `ReentrantLock` + pending teardown draining so failed cleanups never leak a zombie service.
 * - Filters strictly by `windowsOnAllDisplays.get(displayId)` without over-restricting `packageNames`
 *   so dialogs, popups, and cross-package activities on the virtual display are never missed.
 * - 600-node bounded single-pass DFS with `clearCache()` and immediate node recycling.
 * - Single-transaction `typeIntoTarget`: locate + focus + `ACTION_SET_TEXT` + 50ms readback poll
 *   (up to 1500ms) + `ACTION_IME_ENTER` (API 30+) + post-read in ONE `UiAutomation` session!
 */
@SuppressLint("BlockedPrivateApi", "DiscouragedPrivateApi", "PrivateApi")
class PrivilegedTreeAccess(private val privilegedContext: Context) {

    companion object {
        private const val CONNECT_TIMEOUT_MS = 3_000L
        private const val MAX_NODES = 600
        private const val MAX_DEPTH = 48
        private const val READBACK_DEADLINE_MS = 1_500L
        private const val READBACK_POLL_MS = 50L
    }

    /**
     * One-time cached reflection handles for AccessibilityManager & UiAutomation.
     */
    private object ReflectCache {
        val connClass: Class<*> by lazy { Class.forName("android.app.IUiAutomationConnection") }
        val smGetService: Method by lazy {
            Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
        }
        val amAsInterface: Method by lazy {
            Class.forName("android.view.accessibility.IAccessibilityManager\$Stub")
                .getMethod("asInterface", IBinder::class.java)
        }
        val capsField: Field? by lazy {
            runCatching {
                AccessibilityServiceInfo::class.java.getDeclaredField("mCapabilities").apply { isAccessible = true }
            }.getOrNull()
        }
        val uiAutoContextCtor: Constructor<UiAutomation>? by lazy {
            runCatching {
                UiAutomation::class.java.getDeclaredConstructor(Context::class.java, connClass)
                    .apply { isAccessible = true }
            }.getOrNull()
        }
        val uiAutoLooperCtor: Constructor<UiAutomation>? by lazy {
            runCatching {
                UiAutomation::class.java.getDeclaredConstructor(Looper::class.java, connClass)
                    .apply { isAccessible = true }
            }.getOrNull()
        }
        val connectWithTimeout: Method? by lazy {
            runCatching {
                UiAutomation::class.java.getDeclaredMethod(
                    "connectWithTimeout",
                    Int::class.javaPrimitiveType,
                    Long::class.javaPrimitiveType,
                ).apply { isAccessible = true }
            }.getOrNull()
        }
        val connectFlags: Method? by lazy {
            runCatching {
                UiAutomation::class.java.getDeclaredMethod("connect", Int::class.javaPrimitiveType)
                    .apply { isAccessible = true }
            }.getOrNull()
        }
        val connectNoArg: Method? by lazy {
            runCatching {
                UiAutomation::class.java.getDeclaredMethod("connect").apply { isAccessible = true }
            }.getOrNull()
        }
        val disconnectMethod: Method by lazy {
            UiAutomation::class.java.getDeclaredMethod("disconnect").apply { isAccessible = true }
        }
        val clearCacheMethod: Method? by lazy {
            runCatching { UiAutomation::class.java.getMethod("clearCache") }.getOrNull()
        }
        val winPrivateFlags: Method? by lazy {
            runCatching {
                AccessibilityWindowInfo::class.java.getDeclaredMethod("getPrivateFlags").apply { isAccessible = true }
            }.getOrNull()
        }
        val winIsSecure: Method? by lazy {
            runCatching { AccessibilityWindowInfo::class.java.getMethod("isSecure") }.getOrNull()
        }
    }

    private val txLock = ReentrantLock()
    private var pendingClose: (() -> Boolean)? = null
    @Volatile
    private var cachedAm: Any? = null
    @Volatile
    private var cachedRegisterMethods: List<Method>? = null
    @Volatile
    private var cachedUnregisterMethod: Method? = null

    fun isCleanupPending(): Boolean {
        txLock.lock()
        return try {
            pendingClose != null
        } finally {
            txLock.unlock()
        }
    }

    fun drainPendingCleanup(): Boolean {
        txLock.lock()
        return try {
            drainLocked()
        } finally {
            txLock.unlock()
        }
    }

    private fun drainLocked(): Boolean {
        if (txLock.holdCount != 1) return pendingClose == null
        val closer = pendingClose ?: return true
        val cleaned = try {
            closer()
        } catch (_: Throwable) {
            false
        }
        if (cleaned) {
            pendingClose = null
        }
        return cleaned
    }

    fun readDisplay(display: Display, targetPackage: String? = null): TreeReadResult {
        return withAutomation(display) { automation ->
            captureTree(automation, display.displayId, targetPackage)
        }
    }

    /**
     * Reads the live tree and checks if [expect] is still present in ONE transaction.
     * Returns `Pair(matched, freshTree)` so callers can immediately return [freshTree] on mismatch
     * without doing a second read.
     */
    fun verifyTarget(display: Display, expect: TargetExpectation, targetPackage: String? = null): Pair<Boolean, TreeReadResult> {
        val tree = readDisplay(display, targetPackage)
        if (tree.secure) return Pair(false, tree)
        val matched = tree.nodes.any { expect.matchesNode(it) }
        return Pair(matched, tree)
    }

    /**
     * Single-transaction text input modeled on `dsh-Go`'s `typeText` + `setTextAndReadback` + `submitTextNode`:
     * 1. Finds the editable node (by [expect] or current input focus / first visible editable).
     * 2. Rejects password fields natively and verifies `ACTION_SET_TEXT` support.
     * 3. Focuses if needed, invokes `ACTION_SET_TEXT`, and polls readback every 50ms (up to 1500ms).
     * 4. If [submit] is true, tries `ACTION_IME_ENTER` (API 30+); otherwise signals caller to inject `KEYCODE_ENTER`.
     * 5. If `!submit` (or `ACTION_IME_ENTER` handled submit), returns refreshed tree from the same session!
     */
    fun typeIntoTarget(
        display: Display,
        text: String,
        submit: Boolean,
        expect: TargetExpectation? = null,
        targetPackage: String? = null,
        skipPostRead: Boolean = false,
    ): TextInputOutcome {
        if (text.length > 500 || text.indexOf('\u0000') >= 0) {
            return TextInputOutcome(
                ok = false,
                accepted = false,
                readbackText = "",
                needsEnterKeyFallback = false,
                refreshedTree = null,
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
                errorMessage = "Text exceeds 500 chars or contains NUL",
            )
        }

        return withAutomation(display) { automation ->
            runCatching { ReflectCache.clearCacheMethod?.invoke(automation) }
            val windows = readWindowsForDisplay(automation, display.displayId)
            var matchedNode: AccessibilityNodeInfo? = null
            var secure = false
            try {
                for (win in windows) {
                    if (isWindowSecure(win)) {
                        secure = true
                        break
                    }
                    val root = win.root ?: continue
                    try {
                        val candidate = if (expect != null) {
                            findMatchingEditable(root, win.id, expect, 0)
                        } else {
                            findEditableFocus(root)
                        }
                        if (candidate != null) {
                            @Suppress("DEPRECATION")
                            matchedNode = AccessibilityNodeInfo.obtain(candidate)
                            if (candidate !== root) {
                                @Suppress("DEPRECATION")
                                candidate.recycle()
                            }
                            break
                        }
                    } finally {
                        @Suppress("DEPRECATION")
                        root.recycle()
                    }
                }
            } finally {
                for (w in windows) {
                    @Suppress("DEPRECATION")
                    w.recycle()
                }
            }

            if (secure) {
                throw PrivilegedFault(Proto.ERROR.SECURE_WINDOW, "Refusing text input on FLAG_SECURE window")
            }

            val target = matchedNode
                ?: return@withAutomation TextInputOutcome(
                    ok = false,
                    accepted = false,
                    readbackText = "",
                    needsEnterKeyFallback = false,
                    refreshedTree = if (skipPostRead) null else captureTree(automation, display.displayId, targetPackage),
                    errorCode = Proto.ERROR.INPUT_REJECTED,
                    errorMessage = "No matching editable node on display ${display.displayId}",
                )

            try {
                if (target.isPassword) {
                    throw PrivilegedFault(Proto.ERROR.SECURE_WINDOW, "Refusing text input on password field")
                }
                val supportsSetText = target.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_TEXT }
                if (!target.isEditable && !supportsSetText) {
                    return@withAutomation TextInputOutcome(
                        ok = false,
                        accepted = false,
                        readbackText = "",
                        needsEnterKeyFallback = false,
                        refreshedTree = null,
                        errorCode = Proto.ERROR.TEXT_UNSUPPORTED,
                        errorMessage = "Target node does not support ACTION_SET_TEXT",
                    )
                }

                if (!target.isFocused) {
                    target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                    target.refresh()
                }

                val args = Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
                }
                val accepted = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                if (!accepted) {
                    return@withAutomation TextInputOutcome(
                        ok = false,
                        accepted = false,
                        readbackText = "",
                        needsEnterKeyFallback = false,
                        refreshedTree = null,
                        errorCode = Proto.ERROR.INPUT_REJECTED,
                        errorMessage = "ACTION_SET_TEXT returned false",
                    )
                }

                // Readback confirmation loop (dsh-Go: 50ms poll up to 1500ms).
                val deadline = SystemClock.uptimeMillis() + READBACK_DEADLINE_MS
                var readback = ""
                var matched = false
                while (true) {
                    runCatching { ReflectCache.clearCacheMethod?.invoke(automation) }
                    target.refresh()
                    readback = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && target.isShowingHintText) {
                        ""
                    } else {
                        target.text?.toString().orEmpty()
                    }
                    if (readback == text) {
                        matched = true
                        break
                    }
                    val remaining = deadline - SystemClock.uptimeMillis()
                    if (remaining <= 0L) break
                    SystemClock.sleep(minOf(READBACK_POLL_MS, remaining))
                }

                if (!matched && text.isNotEmpty() && readback.isEmpty()) {
                    // Some custom Compose/WebView inputs accept ACTION_SET_TEXT without immediate text echo;
                    // continue cautiously when accepted=true rather than failing falsely, while returning readback.
                }

                var needsEnterFallback = false
                if (submit) {
                    val hasImeEnter = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                        target.actionList.any { it.id == AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id }
                    if (hasImeEnter && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val imeOk = target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                        if (!imeOk) {
                            // Never double-submit on failure (hard rule).
                            return@withAutomation TextInputOutcome(
                                ok = false,
                                accepted = true,
                                readbackText = readback,
                                needsEnterKeyFallback = false,
                                refreshedTree = if (skipPostRead) null else captureTree(automation, display.displayId, targetPackage),
                                errorCode = Proto.ERROR.INPUT_REJECTED,
                                errorMessage = "ACTION_IME_ENTER returned false (no retry)",
                            )
                        }
                    } else {
                        needsEnterFallback = true
                    }
                }

                val postTree = if (skipPostRead || needsEnterFallback) {
                    null
                } else {
                    if (submit) SystemClock.sleep(160L)
                    captureTree(automation, display.displayId, targetPackage)
                }

                TextInputOutcome(
                    ok = true,
                    accepted = true,
                    readbackText = readback,
                    needsEnterKeyFallback = needsEnterFallback,
                    refreshedTree = postTree,
                )
            } finally {
                @Suppress("DEPRECATION")
                target.recycle()
            }
        }
    }

    /**
     * Compatibility entrypoint kept for simple callers.
     */
    fun setFocusedText(display: Display, text: String, targetPackage: String? = null): Boolean {
        val outcome = typeIntoTarget(
            display = display,
            text = text,
            submit = false,
            expect = null,
            targetPackage = targetPackage,
            skipPostRead = true,
        )
        return outcome.ok
    }

    private fun captureTree(
        automation: UiAutomation,
        displayId: Int,
        targetPackage: String?,
    ): TreeReadResult {
        runCatching { ReflectCache.clearCacheMethod?.invoke(automation) }
        val windows = readWindowsForDisplay(automation, displayId)
        var fgPkg = targetPackage.orEmpty()
        var secure = false
        var keyboardVisible = false
        val nodes = ArrayList<RawUiNode>(96)

        for (win in windows) {
            try {
                if (win.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD) {
                    keyboardVisible = true
                }
                if (isWindowSecure(win)) {
                    secure = true
                }
                val winTitle = win.title?.toString().orEmpty()
                val root = win.root
                if (root != null) {
                    try {
                        val pkg = root.packageName?.toString().orEmpty()
                        if (pkg.isNotEmpty() && win.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                            fgPkg = pkg
                        }
                        if (!secure) {
                            collectNodes(root, win.id, winTitle, 0, nodes)
                        }
                    } finally {
                        @Suppress("DEPRECATION")
                        root.recycle()
                    }
                }
            } finally {
                @Suppress("DEPRECATION")
                win.recycle()
            }
        }

        return if (secure) {
            TreeReadResult(
                foregroundPackage = fgPkg,
                secure = true,
                keyboardVisible = keyboardVisible,
                nodes = emptyList(),
            )
        } else {
            TreeReadResult(
                foregroundPackage = fgPkg,
                secure = false,
                keyboardVisible = keyboardVisible,
                nodes = nodes,
            )
        }
    }

    private fun <T> withAutomation(
        display: Display,
        block: (UiAutomation) -> T,
    ): T {
        txLock.lock()
        try {
            if (!drainLocked()) {
                throw PrivilegedFault(Proto.ERROR.TREE_CLEANUP_PENDING, "Previous UiAutomation cleanup pending")
            }

            val am = getAccessibilityManager()
            val ownerToken = Binder()
            val registration = TreeRegistration(
                registerFn = { client ->
                    registerAutomationService(
                        am = am,
                        token = ownerToken,
                        client = client,
                        info = buildServiceInfo(),
                        flags = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES,
                    )
                },
                unregisterFn = { client ->
                    unregisterAutomationService(am, client)
                },
            )

            val connClass = ReflectCache.connClass
            val connection = Proxy.newProxyInstance(
                connClass.classLoader,
                arrayOf(connClass),
            ) { _, method, args ->
                when (method.name) {
                    "connect" -> {
                        val client = args?.getOrNull(0)
                        if (client != null) {
                            runCatching { registration.register(client) }
                        }
                        null
                    }
                    "disconnect", "shutdown" -> {
                        runCatching { registration.unregister() }
                        null
                    }
                    "asBinder", "getWindowToken" -> ownerToken
                    "injectInputEvent", "injectInputEventToInputFilter" -> false
                    "syncInputTransactions" -> null
                    "setRotation", "clearWindowContentFrameStats", "clearWindowAnimationFrameStats" -> false
                    "grantRuntimePermission", "revokeRuntimePermission" -> null
                    "toString" -> "AgentBridgeUiAutomationConnection"
                    "hashCode" -> System.identityHashCode(ownerToken)
                    "equals" -> false
                    else -> defaultReturn(method.returnType)
                }
            }

            var automation: UiAutomation? = null
            pendingClose = {
                registration.close {
                    val auto = automation
                    if (auto != null) {
                        ReflectCache.disconnectMethod.invoke(auto)
                    }
                }
            }

            try {
                val displayContext = privilegedContext.createDisplayContext(display)
                automation = instantiateUiAutomation(displayContext, connection)
                connectAutomation(automation)
                return block(automation)
            } catch (fault: PrivilegedFault) {
                throw fault
            } catch (t: Throwable) {
                throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "UiAutomation failed: ${t.message}", t)
            } finally {
                drainLocked()
            }
        } finally {
            txLock.unlock()
        }
    }

    private fun buildServiceInfo(): AccessibilityServiceInfo =
        AccessibilityServiceInfo().apply {
            // Do NOT restrict packageNames here: windowsOnAllDisplays.get(displayId) already isolates
            // strictly to our virtual display, and omitting packageNames ensures dialogs, popups,
            // permission sheets, and cross-package activities on the virtual display are visible.
            eventTypes = AccessibilityEvent.TYPES_ALL_MASK
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            flags = AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
                AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS or
                AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
            try {
                ReflectCache.capsField?.setInt(this, AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT)
            } catch (_: Throwable) {
            }
        }

    private fun getAccessibilityManager(): Any {
        cachedAm?.let { return it }
        val binder = ReflectCache.smGetService.invoke(null, Context.ACCESSIBILITY_SERVICE) as? IBinder
            ?: throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "accessibility service binder missing")
        val am = ReflectCache.amAsInterface.invoke(null, binder)
            ?: throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "IAccessibilityManager interface null")
        cachedAm = am
        return am
    }

    private fun registerAutomationService(
        am: Any,
        token: IBinder,
        client: Any,
        info: AccessibilityServiceInfo,
        flags: Int,
    ) {
        val userId = Process.myUserHandle().hashCode()
        val methods = cachedRegisterMethods ?: am.javaClass.methods
            .filter { it.name == "registerUiTestAutomationService" }
            .also { cachedRegisterMethods = it }
        for (m in methods) {
            try {
                when (m.parameterTypes.size) {
                    5 -> {
                        m.invoke(am, token, client, info, userId, flags)
                        return
                    }
                    4 -> {
                        m.invoke(am, token, client, info, flags)
                        return
                    }
                }
            } catch (_: IllegalArgumentException) {
            }
        }
        throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "registerUiTestAutomationService signature not found")
    }

    private fun unregisterAutomationService(am: Any, client: Any) {
        val method = cachedUnregisterMethod ?: am.javaClass.methods
            .firstOrNull { it.name == "unregisterUiTestAutomationService" }
            ?.also { cachedUnregisterMethod = it }
            ?: return
        method.invoke(am, client)
    }

    private fun instantiateUiAutomation(displayContext: Context, connection: Any): UiAutomation {
        ReflectCache.uiAutoContextCtor?.let { return it.newInstance(displayContext, connection) }
        val looper = Looper.myLooper() ?: Looper.getMainLooper()
        val looperCtor = ReflectCache.uiAutoLooperCtor
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "UiAutomation constructor unavailable")
        return looperCtor.newInstance(looper, connection)
    }

    private fun connectAutomation(automation: UiAutomation) {
        val flags = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        ReflectCache.connectWithTimeout?.let {
            it.invoke(automation, flags, CONNECT_TIMEOUT_MS)
            return
        }
        ReflectCache.connectFlags?.let {
            it.invoke(automation, flags)
            return
        }
        ReflectCache.connectNoArg?.invoke(automation)
            ?: throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "UiAutomation.connect unavailable")
    }

    private fun readWindowsForDisplay(
        automation: UiAutomation,
        displayId: Int,
    ): List<AccessibilityWindowInfo> {
        val all: SparseArray<List<AccessibilityWindowInfo>> = automation.windowsOnAllDisplays
        return all.get(displayId) ?: emptyList()
    }

    private fun isWindowSecure(win: AccessibilityWindowInfo): Boolean {
        try {
            val flags = (ReflectCache.winPrivateFlags?.invoke(win) as? Int) ?: 0
            if ((flags and WindowManager.LayoutParams.FLAG_SECURE) != 0) return true
        } catch (_: Throwable) {
        }
        try {
            if ((ReflectCache.winIsSecure?.invoke(win) as? Boolean) == true) return true
        } catch (_: Throwable) {
        }
        return false
    }

    private fun findMatchingEditable(
        node: AccessibilityNodeInfo,
        winId: Int,
        expect: TargetExpectation,
        depth: Int,
    ): AccessibilityNodeInfo? {
        if (depth > MAX_DEPTH) return null
        if (node.isVisibleToUser && expect.matchesLiveNode(node, winId)) {
            if (node.isEditable || node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_TEXT }) {
                return node
            }
            // If user tapped a wrapper around an EditText, locate the first editable child inside it.
            val nested = findFirstEditable(node, depth + 1)
            if (nested != null) return nested
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val hit = findMatchingEditable(child, winId, expect, depth + 1)
            if (hit != null) {
                if (hit !== child) {
                    @Suppress("DEPRECATION")
                    child.recycle()
                }
                return hit
            }
            @Suppress("DEPRECATION")
            child.recycle()
        }
        return null
    }

    private fun findEditableFocus(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (focused != null && (focused.isEditable || focused.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_TEXT })) {
            return focused
        }
        if (focused != null && focused !== root) {
            @Suppress("DEPRECATION")
            focused.recycle()
        }
        return findFirstEditable(root, 0)
    }

    private fun findFirstEditable(node: AccessibilityNodeInfo, depth: Int): AccessibilityNodeInfo? {
        if (depth > MAX_DEPTH) return null
        if (node.isEditable && node.isEnabled && node.isVisibleToUser) {
            return node
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val hit = findFirstEditable(child, depth + 1)
            if (hit != null) {
                if (hit !== child) {
                    @Suppress("DEPRECATION")
                    child.recycle()
                }
                return hit
            }
            @Suppress("DEPRECATION")
            child.recycle()
        }
        return null
    }

    private fun extractScrollFlags(node: AccessibilityNodeInfo): Int {
        var mask = 0
        for (a in node.actionList) {
            when (a.id) {
                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> mask = mask or ScrollFlags.FORWARD
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> mask = mask or ScrollFlags.BACKWARD
                AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_UP.id -> mask = mask or ScrollFlags.UP
                AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_DOWN.id -> mask = mask or ScrollFlags.DOWN
                AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_LEFT.id -> mask = mask or ScrollFlags.LEFT
                AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_RIGHT.id -> mask = mask or ScrollFlags.RIGHT
            }
        }
        return mask
    }

    private fun collectNodes(
        node: AccessibilityNodeInfo,
        windowId: Int,
        windowTitle: String,
        depth: Int,
        out: MutableList<RawUiNode>,
    ) {
        if (depth > MAX_DEPTH || out.size >= MAX_NODES) return
        val rect = Rect()
        node.getBoundsInScreen(rect)
        if (node.isVisibleToUser && rect.width() > 0 && rect.height() > 0) {
            val range = node.rangeInfo
            out.add(
                RawUiNode(
                    windowId = windowId,
                    className = node.className?.toString().orEmpty(),
                    viewId = node.viewIdResourceName.orEmpty(),
                    text = node.text?.toString().orEmpty(),
                    contentDescription = node.contentDescription?.toString().orEmpty(),
                    hintText = node.hintText?.toString().orEmpty(),
                    left = rect.left,
                    top = rect.top,
                    right = rect.right,
                    bottom = rect.bottom,
                    clickable = node.isClickable,
                    longClickable = node.isLongClickable,
                    editable = node.isEditable,
                    scrollable = node.isScrollable,
                    checkable = node.isCheckable,
                    checked = node.isChecked,
                    focused = node.isFocused,
                    enabled = node.isEnabled,
                    password = node.isPassword,
                    visibleToUser = node.isVisibleToUser,
                    depth = depth,
                    selected = node.isSelected,
                    heading = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) node.isHeading else false,
                    showingHintText = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) node.isShowingHintText else false,
                    scrollFlags = if (node.isScrollable) extractScrollFlags(node) else 0,
                    stateDescription = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) node.stateDescription?.toString().orEmpty() else "",
                    rangeCurrent = range?.current ?: Float.NaN,
                    rangeMax = range?.max ?: Float.NaN,
                    windowTitle = windowTitle,
                ),
            )
        }
        val count = node.childCount
        for (i in 0 until count) {
            if (out.size >= MAX_NODES) break
            val child = node.getChild(i) ?: continue
            try {
                collectNodes(child, windowId, windowTitle, depth + 1, out)
            } finally {
                @Suppress("DEPRECATION")
                child.recycle()
            }
        }
    }

    private fun defaultReturn(type: Class<*>): Any? = when (type) {
        Boolean::class.javaPrimitiveType -> false
        Int::class.javaPrimitiveType -> 0
        Long::class.javaPrimitiveType -> 0L
        Float::class.javaPrimitiveType -> 0f
        Double::class.javaPrimitiveType -> 0.0
        else -> null
    }
}
