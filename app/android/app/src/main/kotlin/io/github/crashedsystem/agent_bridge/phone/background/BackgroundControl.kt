package io.github.crashedsystem.agent_bridge.phone.background

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import java.util.concurrent.CopyOnWriteArraySet

/**
 * App-process controller managing the Shizuku privileged channel lifecycle, active `owner` slots,
 * screen-off / binder-death abort hooks, and forced process reclamation (`forceReclaim`) whenever
 * a release receipt cannot be verified.
 */
class BackgroundControl(
    private val appContext: Context,
    val starter: ShizukuStarter = ShizukuStarter(appContext),
) {
    private val activeOwners = CopyOnWriteArraySet<String>()
    private val abortCallbacks = CopyOnWriteArraySet<(String) -> Unit>()
    @Volatile
    private var receiverRegistered = false

    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                abortAll("screen_off")
            }
        }
    }

    fun start() {
        starter.startListening()
        starter.addBinderDeadListener {
            abortAll("shizuku_binder_dead")
        }
        if (!receiverRegistered) {
            try {
                appContext.registerReceiver(screenOffReceiver, IntentFilter(Intent.ACTION_SCREEN_OFF))
                receiverRegistered = true
            } catch (_: Throwable) {
            }
        }
    }

    fun stop() {
        abortAll("control_stopped")
        if (receiverRegistered) {
            try {
                appContext.unregisterReceiver(screenOffReceiver)
            } catch (_: Throwable) {
            }
            receiverRegistered = false
        }
        starter.stopListening()
    }

    fun addAbortListener(listener: (reason: String) -> Unit) {
        abortCallbacks.add(listener)
    }

    fun status(): ShizukuStatus = starter.status()

    fun probe(): Bundle = starter.probe()

    fun activeOwnerCount(): Int = activeOwners.size

    fun send(op: String, owner: String, fill: Bundle.() -> Unit = {}): Bundle {
        val req = Bundle().apply {
            putString(Proto.KEY.OP, op)
            putString(Proto.KEY.OWNER, owner)
            if (op == Proto.OP.CREATE || op == Proto.OP.LAUNCH || op == Proto.OP.RELEASE) {
                putInt(Proto.KEY.RELEASE_RECEIPT, 1)
            }
            fill()
        }
        if (op == Proto.OP.CREATE || op == Proto.OP.LAUNCH) {
            activeOwners.add(owner)
        }
        return starter.execute(req)
    }

    /**
     * Releases [owner]'s virtual display and verifies both `released=true` and `taskScopeEmpty=true`.
     * If the receipt is missing or release fails, forcibly unbinds with `remove=true` so Android OS
     * destroys the `vdisplay` process and reclaims every virtual display immediately (ADR #5).
     */
    fun releaseOwner(owner: String): Boolean {
        activeOwners.remove(owner)
        return try {
            val res = send(Proto.OP.RELEASE, owner)
            val ok = res.getBoolean(Proto.KEY.OK, false)
            val released = res.getBoolean(Proto.KEY.RELEASED, false)
            val empty = res.getBoolean(Proto.KEY.TASK_SCOPE_EMPTY, false)
            if (!ok || !released || !empty) {
                starter.forceReclaim()
                activeOwners.clear()
                false
            } else {
                true
            }
        } catch (_: Throwable) {
            starter.forceReclaim()
            activeOwners.clear()
            false
        }
    }

    /**
     * Releases all active owners immediately (called on screen-off, binder death, or manual reset).
     */
    fun abortAll(reason: String) {
        val owners = activeOwners.toList()
        activeOwners.clear()
        if (owners.isNotEmpty()) {
            try {
                val res = starter.execute(Bundle().apply { putString(Proto.KEY.OP, Proto.OP.DESTROY) })
                if (!res.getBoolean(Proto.KEY.OK, false)) {
                    starter.forceReclaim()
                }
            } catch (_: Throwable) {
                starter.forceReclaim()
            }
        } else if (reason == "shizuku_binder_dead") {
            starter.forceReclaim()
        }
        for (cb in abortCallbacks) {
            try {
                cb(reason)
            } catch (_: Throwable) {
            }
        }
    }
}
