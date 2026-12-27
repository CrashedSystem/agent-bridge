package io.github.crashedsystem.agent_bridge.phone.background

import android.content.Context
import android.os.Binder
import android.os.Bundle
import android.os.Process
import androidx.annotation.Keep
import kotlin.system.exitProcess

/**
 * Shizuku UserService entry point executing inside the privileged `shell` (UID 2000) or `root` (UID 0) process.
 *
 * Hard security rules:
 * - Every Binder transaction (including [IPrivilegedDisplay.Stub.SHIZUKU_DESTROY_TRANSACTION])
 *   verifies [Binder.getCallingUid] on the original Binder thread before dispatching.
 * - Rejects unknown callers with `SecurityException("identityChanged")`.
 */
@Keep
class PrivilegedDisplayService : IPrivilegedDisplay.Stub {

    /**
     * Pluggable request handler used by Phase 2's [PrivilegedDisplayHost].
     */
    interface RequestHandler {
        fun handle(request: Bundle): Bundle
        fun destroyAll()
    }

    private val appUid: Int
    private val callerUidProvider: () -> Int
    private val myUidProvider: () -> Int
    private val exitHandler: (Int) -> Unit
    private val handler: RequestHandler?

    /**
     * Default no-arg constructor required by older Shizuku UserService reflection paths.
     */
    @Keep
    constructor() {
        val ctx = resolveFallbackContext()
        this.appUid = resolveAppUid(ctx)
        this.callerUidProvider = { Binder.getCallingUid() }
        this.myUidProvider = { Process.myUid() }
        this.exitHandler = { code -> exitProcess(code) }
        this.handler = ctx?.let { createDefaultHandler(it) }
    }

    /**
     * Context constructor invoked by Shizuku UserService API 13+.
     */
    @Keep
    constructor(context: Context) {
        this.appUid = resolveAppUid(context)
        this.callerUidProvider = { Binder.getCallingUid() }
        this.myUidProvider = { Process.myUid() }
        this.exitHandler = { code -> exitProcess(code) }
        this.handler = createDefaultHandler(context)
    }

    /**
     * Test-only constructor allowing deterministic UID spoofing & destroy verification on JVM.
     */
    internal constructor(
        appUid: Int,
        callerUidProvider: () -> Int,
        myUidProvider: () -> Int,
        exitHandler: (Int) -> Unit = {},
        handler: RequestHandler? = null,
    ) {
        this.appUid = appUid
        this.callerUidProvider = callerUidProvider
        this.myUidProvider = myUidProvider
        this.exitHandler = exitHandler
        this.handler = handler
    }

    override fun verifyCallerOnBinderThread() {
        CallerUidGuard.requireAllowed(
            callingUid = callerUidProvider(),
            appUid = appUid,
            myUid = myUidProvider(),
        )
    }

    override fun onShizukuDestroy() {
        try {
            handler?.destroyAll()
        } catch (_: Throwable) {
        }
        exitHandler(0)
    }

    internal fun invokeShizukuDestroyForTest() {
        verifyCallerOnBinderThread()
        onShizukuDestroy()
    }

    override fun execute(request: Bundle): Bundle {
        // Re-verify caller UID on direct in-process or Binder invocation.
        verifyCallerOnBinderThread()

        val reqVersion = request.getInt(Proto.KEY.PROTOCOL_VERSION, Proto.VERSION)
        if (reqVersion != Proto.VERSION) {
            return Proto.errorBundle(
                Proto.ERROR.IDENTITY_CHANGED,
                "Protocol version mismatch: expected ${Proto.VERSION}, got $reqVersion",
            )
        }

        val op = request.getString(Proto.KEY.OP)?.trim().orEmpty()
        if (op.isEmpty()) {
            return Proto.errorBundle(Proto.ERROR.INVALID_ARGUMENT, "Missing op")
        }

        return try {
            when (op) {
                Proto.OP.PROBE -> Proto.okBundle {
                    putInt(Proto.KEY.UID, myUidProvider())
                    putInt(Proto.KEY.SCOPE_LIMIT, Proto.SCOPE_LIMIT)
                }
                Proto.OP.DESTROY -> {
                    handler?.destroyAll()
                    Proto.okBundle {
                        putBoolean(Proto.KEY.RELEASED, true)
                        putBoolean(Proto.KEY.TASK_SCOPE_EMPTY, true)
                    }
                }
                else -> {
                    val h = handler
                        ?: return Proto.errorBundle(
                            Proto.ERROR.DISPLAY_UNSUPPORTED,
                            "PrivilegedDisplayHost unavailable for op=$op",
                        )
                    h.handle(request)
                }
            }
        } catch (fault: PrivilegedFault) {
            Proto.errorBundle(fault.code, fault.message)
        } catch (sec: SecurityException) {
            if (sec.message == Proto.ERROR.IDENTITY_CHANGED) throw sec
            Proto.errorBundle(Proto.ERROR.INPUT_REJECTED, sec.message ?: "SecurityException")
        } catch (t: Throwable) {
            Proto.errorBundle(Proto.ERROR.INTERNAL_ERROR, t.message ?: t.javaClass.simpleName)
        }
    }

    internal fun executeParams(params: Map<String, Any?>): Map<String, Any?> {
        verifyCallerOnBinderThread()
        val reqVersion = (params[Proto.KEY.PROTOCOL_VERSION] as? Number)?.toInt() ?: Proto.VERSION
        if (reqVersion != Proto.VERSION) {
            return Proto.errorMap(
                Proto.ERROR.IDENTITY_CHANGED,
                "Protocol version mismatch: expected ${Proto.VERSION}, got $reqVersion",
            )
        }
        val op = (params[Proto.KEY.OP] as? String)?.trim().orEmpty()
        if (op.isEmpty()) {
            return Proto.errorMap(Proto.ERROR.INVALID_ARGUMENT, "Missing op")
        }
        return when (op) {
            Proto.OP.PROBE -> Proto.okMap(
                mapOf(
                    Proto.KEY.UID to myUidProvider(),
                    Proto.KEY.SCOPE_LIMIT to Proto.SCOPE_LIMIT,
                ),
            )
            Proto.OP.DESTROY -> {
                handler?.destroyAll()
                Proto.okMap(
                    mapOf(
                        Proto.KEY.RELEASED to true,
                        Proto.KEY.TASK_SCOPE_EMPTY to true,
                    ),
                )
            }
            else -> Proto.errorMap(Proto.ERROR.DISPLAY_UNSUPPORTED, "Unhandled op=$op")
        }
    }

    private fun createDefaultHandler(context: Context): RequestHandler? {
        return try {
            val clazz = Class.forName(
                "io.github.crashedsystem.agent_bridge.phone.background.PrivilegedDisplayHost",
            )
            val ctor = clazz.getConstructor(Context::class.java)
            ctor.newInstance(context) as? RequestHandler
        } catch (_: Throwable) {
            null
        }
    }

    private fun resolveFallbackContext(): Context? {
        return try {
            val at = Class.forName("android.app.ActivityThread")
            val cur = at.getMethod("currentApplication").invoke(null) as? Context
            if (cur != null) return cur
            val sysAt = at.getMethod("systemMain").invoke(null)
            val sysCtx = at.getMethod("getSystemContext").invoke(sysAt) as? Context
            sysCtx?.createPackageContext(Proto.APP_PACKAGE, Context.CONTEXT_IGNORE_SECURITY) ?: sysCtx
        } catch (_: Throwable) {
            null
        }
    }

    private fun resolveAppUid(context: Context?): Int {
        if (context != null) {
            val direct = context.applicationInfo?.uid ?: -1
            if (direct >= 0 && direct != Process.SHELL_UID && direct != 0) {
                return direct
            }
            try {
                val ai = context.packageManager.getApplicationInfo(Proto.APP_PACKAGE, 0)
                if (ai.uid >= 0) return ai.uid
            } catch (_: Throwable) {
            }
        }
        return -1
    }
}
