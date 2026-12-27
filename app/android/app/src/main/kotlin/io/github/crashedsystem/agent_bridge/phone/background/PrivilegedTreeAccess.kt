package io.github.crashedsystem.agent_bridge.phone.background

import android.accessibilityservice.AccessibilityServiceInfo
import android.annotation.SuppressLint
import android.app.UiAutomation
import android.content.Context
import android.graphics.Rect
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.util.SparseArray
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import java.lang.reflect.Proxy
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Immutable snapshot of a single UI node copied out of a short-lived [UiAutomation] transaction.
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
) {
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
        )
    }
}

data class TreeReadResult(
    val foregroundPackage: String,
    val secure: Boolean,
    val keyboardVisible: Boolean,
    val nodes: List<RawUiNode>,
)

/**
 * Short-transaction [UiAutomation] reader operating inside the Shizuku privileged process.
 *
 * Hard rules enforced:
 * - Always sets `UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES` so existing user
 *   accessibility services are never interrupted.
 * - Filters strictly to the target virtual `displayId`.
 * - Always disconnects and unregisters in `finally`; if cleanup fails, marks
 *   [Proto.ERROR.TREE_CLEANUP_PENDING] to block further tree reads.
 */
@SuppressLint("BlockedPrivateApi", "DiscouragedPrivateApi", "PrivateApi")
class PrivilegedTreeAccess(private val privilegedContext: Context) {

    companion object {
        private const val CONNECT_TIMEOUT_MS = 3_000L
        private const val MAX_NODES = 450
        private const val MAX_DEPTH = 40
    }

    private val cleanupPending = AtomicBoolean(false)

    fun isCleanupPending(): Boolean = cleanupPending.get()

    fun readDisplay(display: Display, targetPackage: String? = null): TreeReadResult {
        if (cleanupPending.get()) {
            throw PrivilegedFault(Proto.ERROR.TREE_CLEANUP_PENDING, "Previous UiAutomation cleanup pending")
        }

        return withAutomation(display, targetPackage) { automation ->
            val windows = readWindowsForDisplay(automation, display.displayId)
            var fgPkg = targetPackage.orEmpty()
            var secure = false
            var keyboardVisible = false
            val nodes = ArrayList<RawUiNode>(64)

            for (win in windows) {
                try {
                    if (win.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD) {
                        keyboardVisible = true
                    }
                    if (isWindowSecure(win)) {
                        secure = true
                    }
                    val root = win.root
                    if (root != null) {
                        try {
                            val pkg = root.packageName?.toString().orEmpty()
                            if (pkg.isNotEmpty() && win.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                                fgPkg = pkg
                            }
                            if (!secure) {
                                collectNodes(root, win.id, 0, nodes)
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

            if (secure) {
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
    }

    /**
     * Sets text directly on the currently focused editable node on [display] via
     * `ACTION_SET_TEXT` so Unicode/Korean input works reliably without showing an IME.
     */
    fun setFocusedText(display: Display, text: String, targetPackage: String? = null): Boolean {
        if (cleanupPending.get()) {
            throw PrivilegedFault(Proto.ERROR.TREE_CLEANUP_PENDING, "Previous UiAutomation cleanup pending")
        }

        return withAutomation(display, targetPackage) { automation ->
            val windows = readWindowsForDisplay(automation, display.displayId)
            var applied = false
            for (win in windows) {
                try {
                    if (isWindowSecure(win)) {
                        throw PrivilegedFault(Proto.ERROR.SECURE_WINDOW, "Refusing text input on FLAG_SECURE window")
                    }
                    val root = win.root ?: continue
                    try {
                        val target = findEditableFocus(root)
                        if (target != null) {
                            try {
                                val args = Bundle().apply {
                                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
                                }
                                applied = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                            } finally {
                                if (target !== root) {
                                    @Suppress("DEPRECATION")
                                    target.recycle()
                                }
                            }
                        }
                    } finally {
                        @Suppress("DEPRECATION")
                        root.recycle()
                    }
                    if (applied) break
                } finally {
                    @Suppress("DEPRECATION")
                    win.recycle()
                }
            }
            applied
        }
    }

    private fun <T> withAutomation(
        display: Display,
        targetPackage: String?,
        block: (UiAutomation) -> T,
    ): T {
        val am = getAccessibilityManager()
        val ownerToken = Binder()
        var registeredClient: Any? = null
        var automation: UiAutomation? = null

        val connClass = Class.forName("android.app.IUiAutomationConnection")
        val connection = Proxy.newProxyInstance(
            connClass.classLoader,
            arrayOf(connClass),
        ) { _, method, args ->
            when (method.name) {
                "connect" -> {
                    val client = args?.getOrNull(0)
                    val flags = (args?.getOrNull(1) as? Int)
                        ?: UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
                    registeredClient = client
                    val info = buildServiceInfo(targetPackage)
                    registerAutomationService(
                        am = am,
                        token = ownerToken,
                        client = client,
                        info = info,
                        flags = flags or UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES,
                    )
                    null
                }
                "disconnect", "shutdown" -> {
                    if (registeredClient != null) {
                        unregisterAutomationService(am, registeredClient!!)
                        registeredClient = null
                    }
                    null
                }
                "asBinder" -> ownerToken
                "getWindowToken" -> ownerToken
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

        try {
            val displayContext = privilegedContext.createDisplayContext(display)
            automation = instantiateUiAutomation(displayContext, connection, connClass)
            connectAutomation(automation)
            return block(automation)
        } catch (fault: PrivilegedFault) {
            throw fault
        } catch (t: Throwable) {
            throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "UiAutomation failed: ${t.message}", t)
        } finally {
            var disconnectError: Throwable? = null
            try {
                disconnectAutomation(automation)
            } catch (t: Throwable) {
                disconnectError = t
            }
            if (registeredClient != null) {
                try {
                    unregisterAutomationService(am, registeredClient!!)
                    registeredClient = null
                } catch (t: Throwable) {
                    disconnectError = disconnectError ?: t
                }
            }
            if (disconnectError != null) {
                cleanupPending.set(true)
            }
        }
    }

    private fun buildServiceInfo(targetPackage: String?): AccessibilityServiceInfo =
        AccessibilityServiceInfo().apply {
            eventTypes = AccessibilityServiceInfo.FEEDBACK_ALL_MASK
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            flags = AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
                AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS or
                AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
            if (!targetPackage.isNullOrBlank()) {
                packageNames = arrayOf(targetPackage)
            }
            try {
                val capField = AccessibilityServiceInfo::class.java.getDeclaredField("mCapabilities")
                capField.isAccessible = true
                capField.setInt(this, AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT)
            } catch (_: Throwable) {
            }
        }

    private fun getAccessibilityManager(): Any {
        val sm = Class.forName("android.os.ServiceManager")
        val getService = sm.getMethod("getService", String::class.java)
        val binder = getService.invoke(null, Context.ACCESSIBILITY_SERVICE) as? IBinder
            ?: throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "accessibility service binder missing")
        val stub = Class.forName("android.view.accessibility.IAccessibilityManager\$Stub")
        val asInterface = stub.getMethod("asInterface", IBinder::class.java)
        return asInterface.invoke(null, binder)
            ?: throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "IAccessibilityManager interface null")
    }

    private fun registerAutomationService(
        am: Any,
        token: IBinder,
        client: Any?,
        info: AccessibilityServiceInfo,
        flags: Int,
    ) {
        val userId = Process.myUserHandle().hashCode()
        val methods = am.javaClass.methods.filter { it.name == "registerUiTestAutomationService" }
        for (m in methods) {
            val params = m.parameterTypes
            try {
                when (params.size) {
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
        val method = am.javaClass.methods.firstOrNull { it.name == "unregisterUiTestAutomationService" }
            ?: return
        method.invoke(am, client)
    }

    private fun instantiateUiAutomation(
        displayContext: Context,
        connection: Any,
        connClass: Class<*>,
    ): UiAutomation {
        // Prefer Android 14+ Context constructor, then Looper constructor fallback.
        try {
            val ctor = UiAutomation::class.java.getDeclaredConstructor(Context::class.java, connClass)
            ctor.isAccessible = true
            return ctor.newInstance(displayContext, connection)
        } catch (_: Throwable) {
        }
        val looper = Looper.myLooper() ?: Looper.getMainLooper()
        val ctor = UiAutomation::class.java.getDeclaredConstructor(Looper::class.java, connClass)
        ctor.isAccessible = true
        return ctor.newInstance(looper, connection)
    }

    private fun connectAutomation(automation: UiAutomation) {
        val flags = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        try {
            val m = UiAutomation::class.java.getDeclaredMethod("connectWithTimeout", Int::class.javaPrimitiveType, Long::class.javaPrimitiveType)
            m.isAccessible = true
            m.invoke(automation, flags, CONNECT_TIMEOUT_MS)
            return
        } catch (_: NoSuchMethodException) {
        }
        try {
            val m = UiAutomation::class.java.getDeclaredMethod("connect", Int::class.javaPrimitiveType)
            m.isAccessible = true
            m.invoke(automation, flags)
            return
        } catch (_: NoSuchMethodException) {
        }
        val m = UiAutomation::class.java.getDeclaredMethod("connect")
        m.isAccessible = true
        m.invoke(automation)
    }

    private fun disconnectAutomation(automation: UiAutomation?) {
        if (automation == null) return
        val m = UiAutomation::class.java.getDeclaredMethod("disconnect")
        m.isAccessible = true
        m.invoke(automation)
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
            val m = AccessibilityWindowInfo::class.java.getDeclaredMethod("getPrivateFlags")
            m.isAccessible = true
            val flags = (m.invoke(win) as? Int) ?: 0
            if ((flags and WindowManager.LayoutParams.FLAG_SECURE) != 0) return true
        } catch (_: Throwable) {
        }
        try {
            val m = AccessibilityWindowInfo::class.java.getMethod("isSecure")
            if ((m.invoke(win) as? Boolean) == true) return true
        } catch (_: Throwable) {
        }
        return false
    }

    private fun findEditableFocus(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (focused != null) return focused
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

    private fun collectNodes(
        node: AccessibilityNodeInfo,
        windowId: Int,
        depth: Int,
        out: MutableList<RawUiNode>,
    ) {
        if (depth > MAX_DEPTH || out.size >= MAX_NODES) return
        val rect = Rect()
        node.getBoundsInScreen(rect)
        if (node.isVisibleToUser && rect.width() > 0 && rect.height() > 0) {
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
                ),
            )
        }
        for (i in 0 until node.childCount) {
            if (out.size >= MAX_NODES) break
            val child = node.getChild(i) ?: continue
            try {
                collectNodes(child, windowId, depth + 1, out)
            } finally {
                @Suppress("DEPRECATION")
                child.recycle()
            }
        }
    }

    private fun defaultReturn(returnType: Class<*>): Any? = when (returnType) {
        java.lang.Boolean.TYPE -> false
        java.lang.Integer.TYPE -> 0
        java.lang.Long.TYPE -> 0L
        java.lang.Float.TYPE -> 0f
        java.lang.Double.TYPE -> 0.0
        java.lang.Short.TYPE -> 0.toShort()
        java.lang.Byte.TYPE -> 0.toByte()
        java.lang.Character.TYPE -> '\u0000'
        else -> null
    }
}
