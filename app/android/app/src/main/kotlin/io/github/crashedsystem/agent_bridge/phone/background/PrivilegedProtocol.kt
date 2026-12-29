package io.github.crashedsystem.agent_bridge.phone.background

import android.os.Bundle

/**
 * Shared IPC contract between the app process ([ShizukuStarter] / [BackgroundControl])
 * and the privileged Shizuku process ([PrivilegedDisplayService] / [PrivilegedDisplayHost]).
 *
 * Modelled directly on `dsh-Go`'s `PrivilegedProtocol`: flat [Bundle] payloads supporting
 * single-round-trip target-verified actions, post-action screen return, and release receipts.
 */
object Proto {
    const val VERSION: Int = 1
    const val SCOPE_LIMIT: Int = 3
    const val APP_PACKAGE: String = "io.github.crashedsystem.agent_bridge"

    const val DEFAULT_PORTRAIT_WIDTH: Int = 720
    const val DEFAULT_PORTRAIT_HEIGHT: Int = 1600
    const val DEFAULT_DENSITY_DPI: Int = 320

    object OP {
        const val PROBE = "probe"
        const val CREATE = "create"
        const val LAUNCH = "launch"
        const val READ = "read"
        const val TAP = "tap"
        const val SCROLL = "scroll"
        const val TEXT = "text"
        const val KEY = "key"
        const val COORDINATE = "coordinate"
        const val HANDOFF_TO_MAIN = "handoff_to_main"
        const val RELEASE = "release"
        const val DESTROY = "destroy"
    }

    object ERROR {
        const val DISPLAY_UNSUPPORTED = "displayUnsupported"
        const val DEVICE_LOCKED = "deviceLocked"
        const val SECURE_WINDOW = "secureWindow"
        const val NOT_LAUNCHABLE = "notLaunchable"
        const val LAUNCH_UNCONFIRMED = "launchUnconfirmed"
        const val TARGET_MATCH_REFUSED = "targetMatchRefused"
        const val TEXT_READBACK_MISMATCH = "textReadbackMismatch"
        const val TEXT_UNSUPPORTED = "textUnsupported"
        const val FRAME_NOT_READY = "frameNotReady"
        const val INPUT_REJECTED = "inputRejected"
        const val INPUT_API_UNAVAILABLE = "inputApiUnavailable"
        const val TREE_CLEANUP_PENDING = "treeCleanupPending"
        const val RELEASE_PENDING = "releasePending"
        const val IDENTITY_CHANGED = "identityChanged"
        const val SCOPE_LIMIT_REACHED = "scopeLimitReached"
        const val INVALID_ARGUMENT = "invalidArgument"
        const val INTERNAL_ERROR = "internalError"
    }

    object KEY {
        // Common envelope
        const val PROTOCOL_VERSION = "protocolVersion"
        const val OP = "op"
        const val OWNER = "owner"
        const val OK = "ok"
        const val ERROR = "error"
        const val MESSAGE = "message"

        // Probe
        const val UID = "uid"
        const val SCOPE_LIMIT = "scopeLimit"

        // Display & launch
        const val WIDTH = "width"
        const val HEIGHT = "height"
        const val DENSITY_DPI = "densityDpi"
        const val DISPLAY_ID = "displayId"
        const val PACKAGE = "package"
        const val FOREGROUND_PACKAGE = "foregroundPackage"
        const val RELEASE_RECEIPT = "releaseReceipt"
        const val RELEASED = "released"
        const val TASK_SCOPE_EMPTY = "taskScopeEmpty"

        // Read / screenshot
        const val INCLUDE_IMAGE = "includeImage"
        const val ELEMENTS = "elements"
        const val SECURE = "secure"
        const val JPEG = "jpeg"
        const val IMAGE_WIDTH = "imageWidth"
        const val IMAGE_HEIGHT = "imageHeight"
        const val KEYBOARD_VISIBLE = "keyboardVisible"
        const val PORTRAIT = "portrait"
        const val SETTLE_MS = "settleMs"
        const val SKIP_READ = "skipRead"

        // Pre-action target verification (single-RPC, zero extra OP_READ round-trip)
        const val VERIFY_TARGET = "verifyTarget"
        const val EXPECT_WINDOW_ID = "expectWindowId"
        const val EXPECT_LEFT = "expectLeft"
        const val EXPECT_TOP = "expectTop"
        const val EXPECT_RIGHT = "expectRight"
        const val EXPECT_BOTTOM = "expectBottom"
        const val EXPECT_VIEW_ID = "expectViewId"
        const val EXPECT_LABEL = "expectLabel"
        const val ACTION_ATTEMPTED = "actionAttempted"

        // Input
        const val X = "x"
        const val Y = "y"
        const val X1 = "x1"
        const val Y1 = "y1"
        const val X2 = "x2"
        const val Y2 = "y2"
        const val LONG = "long"
        const val GESTURE = "gesture"
        const val DEADLINE_MS = "deadlineMs"
        const val DURATION_MS = "durationMs"
        const val TEXT = "text"
        const val SUBMIT = "submit"
        const val READBACK_TEXT = "readbackText"
        const val KEY_CODE = "keyCode"
    }

    fun okBundle(block: Bundle.() -> Unit = {}): Bundle = Bundle().apply {
        putBoolean(KEY.OK, true)
        putInt(KEY.PROTOCOL_VERSION, VERSION)
        block()
    }

    fun errorBundle(code: String, message: String? = null, block: Bundle.() -> Unit = {}): Bundle = Bundle().apply {
        putBoolean(KEY.OK, false)
        putInt(KEY.PROTOCOL_VERSION, VERSION)
        putString(KEY.ERROR, code)
        if (!message.isNullOrBlank()) {
            putString(KEY.MESSAGE, message)
        }
        block()
    }

    fun okMap(extra: Map<String, Any?> = emptyMap()): Map<String, Any?> = buildMap {
        put(KEY.OK, true)
        put(KEY.PROTOCOL_VERSION, VERSION)
        putAll(extra)
    }

    fun errorMap(code: String, message: String? = null, extra: Map<String, Any?> = emptyMap()): Map<String, Any?> =
        buildMap {
            put(KEY.OK, false)
            put(KEY.PROTOCOL_VERSION, VERSION)
            put(KEY.ERROR, code)
            if (!message.isNullOrBlank()) put(KEY.MESSAGE, message)
            putAll(extra)
        }
}

object BundleCodec {
    @Suppress("DEPRECATION")
    fun toMap(bundle: Bundle): Map<String, Any?> {
        val keys = bundle.keySet() ?: return emptyMap()
        val out = LinkedHashMap<String, Any?>(keys.size)
        for (k in keys) {
            out[k] = bundle.get(k)
        }
        return out
    }

    fun fromMap(map: Map<String, Any?>): Bundle = Bundle().apply {
        for ((k, v) in map) {
            when (v) {
                null -> Unit
                is Boolean -> putBoolean(k, v)
                is Int -> putInt(k, v)
                is Long -> putLong(k, v)
                is Float -> putFloat(k, v)
                is Double -> putDouble(k, v)
                is String -> putString(k, v)
                is ByteArray -> putByteArray(k, v)
                is Bundle -> putBundle(k, v)
                else -> putString(k, v.toString())
            }
        }
    }
}

/**
 * Typed domain exception converted to standard [Proto.ERROR] responses across IPC.
 */
class PrivilegedFault(
    val code: String,
    override val message: String = code,
    cause: Throwable? = null,
) : RuntimeException(message, cause)

/**
 * Enforces that every incoming Binder transaction originates from the owning app UID
 * or from the privileged process itself (in-process calls).
 */
object CallerUidGuard {
    fun isAllowed(callingUid: Int, appUid: Int, myUid: Int): Boolean {
        if (appUid < 0) return false
        return callingUid == appUid || callingUid == myUid
    }

    fun requireAllowed(callingUid: Int, appUid: Int, myUid: Int) {
        if (!isAllowed(callingUid, appUid, myUid)) {
            throw SecurityException(Proto.ERROR.IDENTITY_CHANGED)
        }
    }
}
