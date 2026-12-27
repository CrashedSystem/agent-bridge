package io.github.crashedsystem.agent_bridge.phone.background

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import rikka.shizuku.Shizuku
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Snapshot of Shizuku / Sui readiness and Android 14+ background display capability.
 */
data class ShizukuStatus(
    val sdkInt: Int,
    val android14Supported: Boolean,
    val shizukuInstalled: Boolean,
    val suiDetected: Boolean,
    val binderAlive: Boolean,
    val permissionGranted: Boolean,
    val serviceBound: Boolean,
    val privilegedUid: Int?,
    val scopeLimit: Int?,
    val detail: String,
) {
    val ready: Boolean
        get() = android14Supported && binderAlive && permissionGranted

    fun toMap(): Map<String, Any?> = mapOf(
        "sdkInt" to sdkInt,
        "android14Supported" to android14Supported,
        "shizukuInstalled" to shizukuInstalled,
        "suiDetected" to suiDetected,
        "binderAlive" to binderAlive,
        "permissionGranted" to permissionGranted,
        "serviceBound" to serviceBound,
        "ready" to ready,
        "privilegedUid" to privilegedUid,
        "scopeLimit" to scopeLimit,
        "detail" to detail,
    )
}

/**
 * App-process transport manager for Shizuku/Sui permission checks, UserService lifecycle,
 * `probe` health verification, and forced process reclamation (`unbindUserService(..., remove=true)`).
 */
class ShizukuStarter(private val appContext: Context) {

    companion object {
        const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
        const val REQ_SHIZUKU_PERMISSION = 4201
        private const val BIND_TIMEOUT_MS = 8_000L
        private const val PROCESS_SUFFIX = "vdisplay"
    }

    private val lock = Any()
    private val serviceRef = AtomicReference<IPrivilegedDisplay?>(null)
    private var activeConnection: ServiceConnection? = null
    private var activeArgs: Shizuku.UserServiceArgs? = null
    @Volatile
    private var lastPrivilegedUid: Int? = null
    @Volatile
    private var lastScopeLimit: Int? = null
    @Volatile
    private var listenersRegistered = false
    @Volatile
    private var permissionCallback: ((Boolean) -> Unit)? = null

    private val binderDeadCallbacks = CopyOnWriteArrayList<() -> Unit>()
    private val statusCallbacks = CopyOnWriteArrayList<(ShizukuStatus) -> Unit>()

    private val onBinderReceived = Shizuku.OnBinderReceivedListener {
        notifyStatusChanged()
    }

    private val onBinderDead = Shizuku.OnBinderDeadListener {
        clearLocalBinding()
        for (cb in binderDeadCallbacks) {
            try {
                cb()
            } catch (_: Throwable) {
            }
        }
        notifyStatusChanged()
    }

    private val onPermissionResult = Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
        if (requestCode == REQ_SHIZUKU_PERMISSION) {
            val granted = grantResult == PackageManager.PERMISSION_GRANTED
            val cb = permissionCallback
            permissionCallback = null
            cb?.invoke(granted)
            notifyStatusChanged()
        }
    }

    fun startListening() {
        synchronized(lock) {
            if (listenersRegistered) return
            listenersRegistered = true
        }
        try {
            Shizuku.addBinderReceivedListenerSticky(onBinderReceived)
            Shizuku.addBinderDeadListener(onBinderDead)
            Shizuku.addRequestPermissionResultListener(onPermissionResult)
        } catch (_: Throwable) {
        }
    }

    fun stopListening() {
        synchronized(lock) {
            if (!listenersRegistered) return
            listenersRegistered = false
        }
        try {
            Shizuku.removeBinderReceivedListener(onBinderReceived)
            Shizuku.removeBinderDeadListener(onBinderDead)
            Shizuku.removeRequestPermissionResultListener(onPermissionResult)
        } catch (_: Throwable) {
        }
    }

    fun addBinderDeadListener(listener: () -> Unit) {
        binderDeadCallbacks.addIfAbsent(listener)
    }

    fun addStatusListener(listener: (ShizukuStatus) -> Unit) {
        statusCallbacks.addIfAbsent(listener)
    }

    fun isShizukuInstalled(): Boolean {
        return try {
            appContext.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun isSuiDetected(): Boolean {
        return try {
            val suiClass = Class.forName("rikka.sui.Sui")
            val m = suiClass.getMethod("isSui")
            (m.invoke(null) as? Boolean) == true
        } catch (_: Throwable) {
            false
        }
    }

    fun isBinderAlive(): Boolean {
        return try {
            Shizuku.pingBinder()
        } catch (_: Throwable) {
            false
        }
    }

    fun hasPermission(): Boolean {
        if (!isBinderAlive()) return false
        return try {
            if (Shizuku.isPreV11()) false
            else Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        } catch (_: Throwable) {
            false
        }
    }

    fun status(): ShizukuStatus {
        val sdk = Build.VERSION.SDK_INT
        val android14 = sdk >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE
        val installed = isShizukuInstalled()
        val sui = isSuiDetected()
        val alive = isBinderAlive()
        val granted = hasPermission()
        val bound = serviceRef.get()?.asBinder()?.isBinderAlive == true
        val detail = when {
            !android14 -> "Android 14 (API 34) 이상에서만 백그라운드 가상 디스플레이를 지원합니다 (현재 API $sdk)."
            !alive && !installed && !sui -> "Shizuku 또는 Sui가 설치되어 있지 않습니다."
            !alive -> "Shizuku 서비스가 실행 중이 아닙니다. Shizuku 앱에서 무선 디버깅으로 시작하세요."
            !granted -> "Shizuku 권한 승인이 필요합니다."
            bound -> "Shizuku 특권 서비스 연결됨 (UID ${lastPrivilegedUid ?: "?"})."
            else -> "Shizuku 준비됨 (작업 시 특권 디스플레이 서비스 자동 연결)."
        }
        return ShizukuStatus(
            sdkInt = sdk,
            android14Supported = android14,
            shizukuInstalled = installed,
            suiDetected = sui,
            binderAlive = alive,
            permissionGranted = granted,
            serviceBound = bound,
            privilegedUid = lastPrivilegedUid,
            scopeLimit = lastScopeLimit,
            detail = detail,
        )
    }

    fun requestPermission(onResult: (Boolean) -> Unit) {
        startListening()
        if (!isBinderAlive()) {
            onResult(false)
            return
        }
        if (hasPermission()) {
            onResult(true)
            return
        }
        try {
            if (Shizuku.isPreV11()) {
                onResult(false)
                return
            }
            permissionCallback = onResult
            Shizuku.requestPermission(REQ_SHIZUKU_PERMISSION)
        } catch (_: Throwable) {
            permissionCallback = null
            onResult(false)
        }
    }

    /**
     * Binds [PrivilegedDisplayService] inside Shizuku if not already bound.
     * Must NOT be invoked on the main UI thread when waiting synchronously.
     */
    fun ensureConnected(timeoutMs: Long = BIND_TIMEOUT_MS): IPrivilegedDisplay {
        val existing = serviceRef.get()
        if (existing != null && existing.asBinder().isBinderAlive) {
            return existing
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "Android 14+ required")
        }
        if (!isBinderAlive()) {
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "Shizuku binder not running")
        }
        if (!hasPermission()) {
            throw PrivilegedFault(Proto.ERROR.IDENTITY_CHANGED, "Shizuku permission not granted")
        }

        val latch = CountDownLatch(1)
        val boundRef = AtomicReference<IPrivilegedDisplay?>(null)
        val isDebuggable = (appContext.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        val appVersionCode = try {
            @Suppress("DEPRECATION")
            val pi = appContext.packageManager.getPackageInfo(appContext.packageName, 0)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) pi.longVersionCode.toInt() else pi.versionCode
        } catch (_: Throwable) {
            Proto.VERSION
        }

        val args = Shizuku.UserServiceArgs(
            ComponentName(appContext.packageName, PrivilegedDisplayService::class.java.name),
        )
            .daemon(false)
            .processNameSuffix(PROCESS_SUFFIX)
            .debuggable(isDebuggable)
            .version(appVersionCode)

        val conn = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                val iface = IPrivilegedDisplay.Stub.asInterface(service)
                serviceRef.set(iface)
                boundRef.set(iface)
                latch.countDown()
                notifyStatusChanged()
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                clearLocalBinding()
                notifyStatusChanged()
            }
        }

        synchronized(lock) {
            activeArgs = args
            activeConnection = conn
        }

        try {
            Shizuku.bindUserService(args, conn)
        } catch (t: Throwable) {
            clearLocalBinding()
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "bindUserService failed: ${t.message}", t)
        }

        val ok = latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        val bound = boundRef.get()
        if (!ok || bound == null || !bound.asBinder().isBinderAlive) {
            forceReclaim()
            throw PrivilegedFault(Proto.ERROR.DISPLAY_UNSUPPORTED, "Timed out binding PrivilegedDisplayService")
        }
        return bound
    }

    /**
     * Executes a single request Bundle over Binder IPC.
     * NEVER auto-retries uncertain/mutating calls on disconnect or timeout.
     */
    fun execute(request: Bundle): Bundle {
        request.putInt(Proto.KEY.PROTOCOL_VERSION, Proto.VERSION)
        val svc = ensureConnected()
        return try {
            svc.execute(request)
        } catch (t: Throwable) {
            if (!svc.asBinder().isBinderAlive) {
                clearLocalBinding()
            }
            throw PrivilegedFault(Proto.ERROR.INTERNAL_ERROR, "IPC execute failed: ${t.message}", t)
        }
    }

    fun probe(): Bundle {
        val req = Bundle().apply {
            putString(Proto.KEY.OP, Proto.OP.PROBE)
        }
        val res = execute(req)
        if (res.getBoolean(Proto.KEY.OK, false)) {
            lastPrivilegedUid = res.getInt(Proto.KEY.UID, -1).takeIf { it >= 0 }
            lastScopeLimit = res.getInt(Proto.KEY.SCOPE_LIMIT, Proto.SCOPE_LIMIT)
            notifyStatusChanged()
        }
        return res
    }

    /**
     * Unbinds and terminates (`remove = true`) the Shizuku `vdisplay` UserService process so
     * Android OS immediately reclaims any virtual displays owned by that process.
     */
    fun forceReclaim() {
        val args: Shizuku.UserServiceArgs?
        val conn: ServiceConnection?
        synchronized(lock) {
            args = activeArgs
            conn = activeConnection
            activeArgs = null
            activeConnection = null
        }
        serviceRef.set(null)
        lastPrivilegedUid = null
        if (args != null && conn != null) {
            try {
                Shizuku.unbindUserService(args, conn, true)
            } catch (_: Throwable) {
            }
        }
        notifyStatusChanged()
    }

    private fun clearLocalBinding() {
        synchronized(lock) {
            activeArgs = null
            activeConnection = null
        }
        serviceRef.set(null)
        lastPrivilegedUid = null
    }

    private fun notifyStatusChanged() {
        val snapshot = status()
        for (cb in statusCallbacks) {
            try {
                cb(snapshot)
            } catch (_: Throwable) {
            }
        }
    }
}
