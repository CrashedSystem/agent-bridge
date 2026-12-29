package io.github.crashedsystem.agent_bridge.phone.background

import android.content.Context
import android.os.Bundle
import androidx.annotation.Keep

/**
 * Multi-scope router inside the Shizuku privileged process isolating up to [Proto.SCOPE_LIMIT] (3)
 * independent virtual display owners (`OwnerScopes`) and verifying release receipts.
 */
@Keep
class PrivilegedDisplayHost private constructor(
    private val scopeLimit: Int,
    private val slotFactory: (owner: String) -> DisplaySlot,
) : PrivilegedDisplayService.RequestHandler {

    /**
     * Abstraction of one owner's isolated virtual display engine ([PrivilegedDisplayCore]).
     * Extended methods have default fallbacks so lightweight test fakes remain concise.
     */
    interface DisplaySlot {
        fun create(width: Int, height: Int, densityDpi: Int): Bundle
        fun launch(pkg: String): Bundle
        fun read(includeImage: Boolean): Bundle
        fun tap(x: Float, y: Float, longPress: Boolean, deadlineMs: Long): Bundle
        fun scroll(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long): Bundle
        fun text(text: String, submit: Boolean): Bundle
        fun key(keyCode: Int): Bundle
        fun handoffToMain(): Bundle
        fun release(): Bundle

        fun tapWithOptions(
            x: Float,
            y: Float,
            longPress: Boolean,
            deadlineMs: Long,
            expect: TargetExpectation?,
            settleMs: Long,
            skipRead: Boolean,
        ): Bundle = tap(x, y, longPress, deadlineMs)

        fun scrollWithOptions(
            x1: Float,
            y1: Float,
            x2: Float,
            y2: Float,
            durationMs: Long,
            settleMs: Long,
            skipRead: Boolean,
        ): Bundle = scroll(x1, y1, x2, y2, durationMs)

        fun textWithOptions(
            text: String,
            submit: Boolean,
            expect: TargetExpectation?,
            settleMs: Long,
            skipRead: Boolean,
        ): Bundle = text(text, submit)

        fun keyWithOptions(keyCode: Int, settleMs: Long, skipRead: Boolean): Bundle = key(keyCode)

        fun coordinate(
            gesture: String,
            x: Float,
            y: Float,
            x2: Float,
            y2: Float,
            durationMs: Long,
            deadlineMs: Long,
        ): Bundle = when (gesture.lowercase()) {
            "swipe" -> scroll(x, y, x2, y2, durationMs)
            "long" -> tap(x, y, true, deadlineMs)
            else -> tap(x, y, false, deadlineMs)
        }
    }

    @Keep
    constructor(context: Context) : this(
        scopeLimit = Proto.SCOPE_LIMIT,
        slotFactory = { owner -> PrivilegedDisplayCore(context, owner) },
    )

    internal constructor(
        scopeLimit: Int = Proto.SCOPE_LIMIT,
        slotFactory: (owner: String) -> DisplaySlot,
        @Suppress("UNUSED_PARAMETER") forTest: Boolean = true,
    ) : this(scopeLimit, slotFactory)

    private val lock = Any()
    private val scopes = LinkedHashMap<String, DisplaySlot>()
    private val releasePendingOwners = HashSet<String>()

    fun activeOwnerCount(): Int = synchronized(lock) { scopes.size }

    fun hasReleasePending(owner: String): Boolean = synchronized(lock) { releasePendingOwners.contains(owner) }

    override fun handle(request: Bundle): Bundle {
        val op = request.getString(Proto.KEY.OP)?.trim().orEmpty()
        if (op == Proto.OP.DESTROY) {
            destroyAll()
            return Proto.okBundle {
                putBoolean(Proto.KEY.RELEASED, true)
                putBoolean(Proto.KEY.TASK_SCOPE_EMPTY, true)
            }
        }

        val owner = request.getString(Proto.KEY.OWNER)?.trim().orEmpty()
        if (owner.isEmpty()) {
            return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Missing owner scope")
        }

        if (op != Proto.OP.RELEASE && hasReleasePending(owner)) {
            return Proto.errorBundle(Proto.ERROR.RELEASE_PENDING, "Previous release still pending for owner=$owner")
        }

        return when (op) {
            Proto.OP.CREATE -> {
                requireReleaseReceipt(request)
                val slot = getOrCreateSlot(owner)
                val w = request.getInt(Proto.KEY.WIDTH, Proto.DEFAULT_PORTRAIT_WIDTH)
                val h = request.getInt(Proto.KEY.HEIGHT, Proto.DEFAULT_PORTRAIT_HEIGHT)
                val dpi = request.getInt(Proto.KEY.DENSITY_DPI, Proto.DEFAULT_DENSITY_DPI)
                slot.create(w, h, dpi)
            }
            Proto.OP.LAUNCH -> {
                requireReleaseReceipt(request)
                val pkg = request.getString(Proto.KEY.PACKAGE)?.trim().orEmpty()
                if (pkg.isEmpty()) return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Missing package")
                val slot = getOrCreateSlot(owner)
                slot.launch(pkg)
            }
            Proto.OP.READ -> {
                val slot = requireExistingSlot(owner)
                val includeImage = request.getBoolean(Proto.KEY.INCLUDE_IMAGE, false)
                slot.read(includeImage)
            }
            Proto.OP.TAP -> {
                val slot = requireExistingSlot(owner)
                val x = request.getFloat(Proto.KEY.X, Float.NaN)
                val y = request.getFloat(Proto.KEY.Y, Float.NaN)
                if (x.isNaN() || y.isNaN()) return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Missing tap x/y")
                val longPress = request.getBoolean(Proto.KEY.LONG, false)
                val deadlineMs = request.getLong(Proto.KEY.DEADLINE_MS, 0L)
                val expect = parseTargetExpectation(request)
                val settleMs = request.getLong(Proto.KEY.SETTLE_MS, 180L)
                val skipRead = request.getBoolean(Proto.KEY.SKIP_READ, false)
                slot.tapWithOptions(x, y, longPress, deadlineMs, expect, settleMs, skipRead)
            }
            Proto.OP.SCROLL -> {
                val slot = requireExistingSlot(owner)
                val x1 = request.getFloat(Proto.KEY.X1, Float.NaN)
                val y1 = request.getFloat(Proto.KEY.Y1, Float.NaN)
                val x2 = request.getFloat(Proto.KEY.X2, Float.NaN)
                val y2 = request.getFloat(Proto.KEY.Y2, Float.NaN)
                if (x1.isNaN() || y1.isNaN() || x2.isNaN() || y2.isNaN()) {
                    return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Missing scroll coordinates")
                }
                val durationMs = request.getLong(Proto.KEY.DURATION_MS, 360L)
                val settleMs = request.getLong(Proto.KEY.SETTLE_MS, 180L)
                val skipRead = request.getBoolean(Proto.KEY.SKIP_READ, false)
                slot.scrollWithOptions(x1, y1, x2, y2, durationMs, settleMs, skipRead)
            }
            Proto.OP.TEXT -> {
                val slot = requireExistingSlot(owner)
                val text = request.getString(Proto.KEY.TEXT) ?: ""
                val submit = request.getBoolean(Proto.KEY.SUBMIT, false)
                val expect = parseTargetExpectation(request)
                val settleMs = request.getLong(Proto.KEY.SETTLE_MS, 180L)
                val skipRead = request.getBoolean(Proto.KEY.SKIP_READ, false)
                slot.textWithOptions(text, submit, expect, settleMs, skipRead)
            }
            Proto.OP.KEY -> {
                val slot = requireExistingSlot(owner)
                val keyCode = request.getInt(Proto.KEY.KEY_CODE, -1)
                if (keyCode <= 0) return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Invalid keyCode")
                val settleMs = request.getLong(Proto.KEY.SETTLE_MS, 180L)
                val skipRead = request.getBoolean(Proto.KEY.SKIP_READ, false)
                slot.keyWithOptions(keyCode, settleMs, skipRead)
            }
            Proto.OP.COORDINATE -> {
                val slot = requireExistingSlot(owner)
                val gesture = request.getString(Proto.KEY.GESTURE) ?: "tap"
                val x = request.getFloat(Proto.KEY.X, Float.NaN)
                val y = request.getFloat(Proto.KEY.Y, Float.NaN)
                if (x.isNaN() || y.isNaN()) return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Missing coordinate x/y")
                val x2 = request.getFloat(Proto.KEY.X2, x)
                val y2 = request.getFloat(Proto.KEY.Y2, y)
                val durationMs = request.getLong(Proto.KEY.DURATION_MS, 400L)
                val deadlineMs = request.getLong(Proto.KEY.DEADLINE_MS, 0L)
                slot.coordinate(gesture, x, y, x2, y2, durationMs, deadlineMs)
            }
            Proto.OP.HANDOFF_TO_MAIN -> {
                val slot = requireExistingSlot(owner)
                slot.handoffToMain()
            }
            Proto.OP.RELEASE -> {
                requireReleaseReceipt(request)
                releaseSlot(owner)
            }
            else -> Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Unknown op=$op")
        }
    }

    private fun parseTargetExpectation(request: Bundle): TargetExpectation? {
        if (!request.getBoolean(Proto.KEY.VERIFY_TARGET, false)) return null
        return TargetExpectation(
            windowId = request.getInt(Proto.KEY.EXPECT_WINDOW_ID, 0),
            left = request.getInt(Proto.KEY.EXPECT_LEFT, 0),
            top = request.getInt(Proto.KEY.EXPECT_TOP, 0),
            right = request.getInt(Proto.KEY.EXPECT_RIGHT, 0),
            bottom = request.getInt(Proto.KEY.EXPECT_BOTTOM, 0),
            viewId = request.getString(Proto.KEY.EXPECT_VIEW_ID).orEmpty(),
            label = request.getString(Proto.KEY.EXPECT_LABEL).orEmpty(),
        )
    }

    internal fun handleOpForTest(
        op: String,
        owner: String,
        releaseReceipt: Int = 1,
        pkg: String = "",
    ): String {
        if (op == Proto.OP.DESTROY) {
            destroyAll()
            return "ok"
        }
        if (owner.isBlank()) return Proto.ERROR.INVALID_ARGUMENT
        if (op != Proto.OP.RELEASE && hasReleasePending(owner)) return Proto.ERROR.RELEASE_PENDING
        return try {
            when (op) {
                Proto.OP.CREATE -> {
                    if (releaseReceipt != 1) throw PrivilegedFault(Proto.ERROR.INVALID_ARGUMENT, "releaseReceipt=1 required")
                    getOrCreateSlot(owner).create(Proto.DEFAULT_PORTRAIT_WIDTH, Proto.DEFAULT_PORTRAIT_HEIGHT, Proto.DEFAULT_DENSITY_DPI)
                    "ok"
                }
                Proto.OP.LAUNCH -> {
                    if (releaseReceipt != 1) throw PrivilegedFault(Proto.ERROR.INVALID_ARGUMENT, "releaseReceipt=1 required")
                    getOrCreateSlot(owner).launch(pkg)
                    "ok"
                }
                Proto.OP.RELEASE -> {
                    if (releaseReceipt != 1) throw PrivilegedFault(Proto.ERROR.INVALID_ARGUMENT, "releaseReceipt=1 required")
                    val slot = synchronized(lock) { scopes[owner] } ?: return "ok"
                    try {
                        slot.release()
                        synchronized(lock) {
                            scopes.remove(owner)
                            releasePendingOwners.remove(owner)
                        }
                        "ok"
                    } catch (_: Throwable) {
                        synchronized(lock) { releasePendingOwners.add(owner) }
                        Proto.ERROR.RELEASE_PENDING
                    }
                }
                else -> Proto.ERROR.INVALID_ARGUMENT
            }
        } catch (fault: PrivilegedFault) {
            fault.code
        }
    }

    override fun destroyAll() {
        val snapshot: List<DisplaySlot> = synchronized(lock) {
            val all = scopes.values.toList()
            scopes.clear()
            releasePendingOwners.clear()
            all
        }
        for (slot in snapshot) {
            try {
                slot.release()
            } catch (_: Throwable) {
            }
        }
    }

    private fun requireReleaseReceipt(request: Bundle) {
        if (request.getInt(Proto.KEY.RELEASE_RECEIPT, 0) != 1) {
            throw PrivilegedFault(Proto.ERROR.INVALID_ARGUMENT, "releaseReceipt=1 required")
        }
    }

    private fun getOrCreateSlot(owner: String): DisplaySlot = synchronized(lock) {
        scopes[owner]?.let { return it }
        if (scopes.size >= scopeLimit) {
            throw PrivilegedFault(
                Proto.ERROR.SCOPE_LIMIT_REACHED,
                "Active display slot limit ($scopeLimit) reached",
            )
        }
        val created = slotFactory(owner)
        scopes[owner] = created
        created
    }

    private fun requireExistingSlot(owner: String): DisplaySlot = synchronized(lock) {
        scopes[owner] ?: throw PrivilegedFault(
            Proto.ERROR.DISPLAY_UNSUPPORTED,
            "No virtual display allocated for owner=$owner",
        )
    }

    private fun releaseSlot(owner: String): Bundle {
        val slot = synchronized(lock) { scopes[owner] }
            ?: return Proto.okBundle {
                putBoolean(Proto.KEY.RELEASED, true)
                putBoolean(Proto.KEY.TASK_SCOPE_EMPTY, true)
            }
        return try {
            val res = slot.release()
            val released = res.getBoolean(Proto.KEY.RELEASED, false)
            val empty = res.getBoolean(Proto.KEY.TASK_SCOPE_EMPTY, false)
            synchronized(lock) {
                if (released && empty) {
                    scopes.remove(owner)
                    releasePendingOwners.remove(owner)
                } else {
                    releasePendingOwners.add(owner)
                }
            }
            res
        } catch (t: Throwable) {
            synchronized(lock) { releasePendingOwners.add(owner) }
            Proto.errorBundle(Proto.ERROR.RELEASE_PENDING, "Release failed for owner=$owner: ${t.message}")
        }
    }
}
