package io.github.crashedsystem.agent_bridge.phone

import android.app.Activity
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.crashedsystem.agent_bridge.AgentNotifications
import io.github.crashedsystem.agent_bridge.phone.background.BackgroundControl
import io.github.crashedsystem.agent_bridge.phone.background.BackgroundDisplay
import io.github.crashedsystem.agent_bridge.phone.background.Proto
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Coordinates the native [BackgroundControl], [SafetyGate] (with 30s native approval card),
 * and [BackgroundDisplay] with Flutter's [MethodChannel].
 */
class PhoneBridge(
    private val activity: Activity,
    private val channelProvider: () -> MethodChannel?,
) {
    private data class PendingApproval(
        val latch: CountDownLatch = CountDownLatch(1),
        val choice: AtomicReference<SafetyGate.ApprovalChoice> = AtomicReference(SafetyGate.ApprovalChoice.CANCEL),
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "agent-bridge-phone-control").apply { isDaemon = true }
    }
    private val pendingApprovals = ConcurrentHashMap<String, PendingApproval>()

    val control: BackgroundControl = BackgroundControl(activity.applicationContext)

    val safetyGate: SafetyGate = SafetyGate(
        approvalHandler = { prompt -> requestUserApproval(prompt) },
    )

    val display: BackgroundDisplay = BackgroundDisplay(
        appContext = activity.applicationContext,
        control = control,
        safetyGate = safetyGate,
    )

    fun start() {
        control.starter.addStatusListener { st ->
            val map = st.toMap().toMutableMap()
            map["activeOwners"] = control.activeOwnerCount()
            mainHandler.post {
                channelProvider()?.invokeMethod("onPhoneStatusChanged", map)
            }
        }
        control.start()
    }

    fun destroy() {
        for (entry in pendingApprovals.values) {
            entry.choice.set(SafetyGate.ApprovalChoice.CANCEL)
            entry.latch.countDown()
        }
        pendingApprovals.clear()
        control.stop()
        worker.shutdownNow()
    }

    /**
     * Handles `phone*` methods on the shared platform MethodChannel.
     * Returns `true` if handled, `false` to fall through to other handlers.
     */
    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "phoneGetStatus" -> {
                val st = control.status().toMap().toMutableMap()
                st["activeOwners"] = control.activeOwnerCount()
                result.success(st)
                return true
            }
            "phoneOpenShizuku" -> {
                val launched = try {
                    val intent = activity.packageManager
                        .getLaunchIntentForPackage(io.github.crashedsystem.agent_bridge.phone.background.ShizukuStarter.SHIZUKU_PACKAGE)
                    if (intent != null) {
                        intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                        activity.startActivity(intent)
                        true
                    } else {
                        false
                    }
                } catch (_: Throwable) {
                    false
                }
                result.success(launched)
                return true
            }
            "phoneRequestShizukuPermission" -> {
                control.starter.requestPermission { granted ->
                    mainHandler.post { result.success(granted) }
                }
                return true
            }
            "phoneProbe" -> {
                worker.execute {
                    val map = try {
                        val res = control.probe()
                        mapOf(
                            "ok" to res.getBoolean(Proto.KEY.OK, false),
                            "uid" to res.getInt(Proto.KEY.UID, -1),
                            "scopeLimit" to res.getInt(Proto.KEY.SCOPE_LIMIT, Proto.SCOPE_LIMIT),
                            "error" to res.getString(Proto.KEY.ERROR),
                            "message" to res.getString(Proto.KEY.MESSAGE),
                            "status" to control.status().toMap(),
                        )
                    } catch (t: Throwable) {
                        mapOf(
                            "ok" to false,
                            "error" to Proto.ERROR.DISPLAY_UNSUPPORTED,
                            "message" to (t.message ?: t.javaClass.simpleName),
                            "status" to control.status().toMap(),
                        )
                    }
                    mainHandler.post { result.success(map) }
                }
                return true
            }
            "phoneReleaseAll" -> {
                worker.execute {
                    val ok = try {
                        display.release()
                        control.abortAll("user_release")
                        true
                    } catch (_: Throwable) {
                        false
                    }
                    mainHandler.post { result.success(ok) }
                }
                return true
            }
            "phoneEndTurn" -> {
                worker.execute {
                    try {
                        display.endTurn()
                    } catch (_: Throwable) {
                    }
                    mainHandler.post { result.success(true) }
                }
                return true
            }
            "phoneToolCatalog" -> {
                result.success(
                    mapOf(
                        "tools" to PhoneToolCatalog.toJsonList(),
                        "systemPrompt" to PhoneAgentPrompt.SYSTEM_SECTION,
                    ),
                )
                return true
            }
            "phoneInvokeTool" -> {
                val name = call.argument<String>("name")?.trim().orEmpty()
                @Suppress("UNCHECKED_CAST")
                val args = (call.argument<Map<String, Any?>>("args")) ?: emptyMap()
                worker.execute {
                    val out = try {
                        display.invokeTool(name, args).toMap()
                    } catch (t: Throwable) {
                        mapOf(
                            "ok" to false,
                            "error" to Proto.ERROR.INTERNAL_ERROR,
                            "text" to "기기 제어 도구 실행 오류: ${t.message ?: t.javaClass.simpleName}",
                        )
                    }
                    mainHandler.post { result.success(out) }
                }
                return true
            }
            "phoneRespondApproval" -> {
                val approvalId = call.argument<String>("approvalId").orEmpty()
                val choiceStr = call.argument<String>("choice").orEmpty()
                val choice = when (choiceStr) {
                    "allow_once" -> SafetyGate.ApprovalChoice.ALLOW_ONCE
                    "allow_turn", "allow_session" -> SafetyGate.ApprovalChoice.ALLOW_TURN
                    else -> SafetyGate.ApprovalChoice.CANCEL
                }
                val entry = pendingApprovals.remove(approvalId)
                if (entry != null) {
                    entry.choice.set(choice)
                    entry.latch.countDown()
                    result.success(true)
                } else {
                    result.success(false)
                }
                return true
            }
            else -> return false
        }
    }

    private fun requestUserApproval(prompt: SafetyGate.ApprovalPrompt): SafetyGate.ApprovalChoice {
        val approvalId = "phone_apr_${UUID.randomUUID().toString().take(8)}"
        val pending = PendingApproval()
        pendingApprovals[approvalId] = pending

        val payload = mapOf(
            "approvalId" to approvalId,
            "action" to prompt.action,
            "packageName" to prompt.packageName,
            "title" to prompt.title,
            "detail" to prompt.detail,
            "timeoutMs" to prompt.timeoutMs,
        )

        mainHandler.post {
            channelProvider()?.invokeMethod("onPhoneApprovalRequest", payload)
            try {
                AgentNotifications.show(
                    context = activity.applicationContext,
                    id = 8800 + (approvalId.hashCode() and 0xFF),
                    channelId = AgentNotifications.CHANNEL_APPROVALS,
                    title = "기기 제어 승인 필요 · ${prompt.title}",
                    body = prompt.detail,
                    engine = null,
                    sessionId = null,
                )
            } catch (_: Throwable) {
            }
        }

        val completed = try {
            pending.latch.await(prompt.timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            false
        }
        pendingApprovals.remove(approvalId)
        if (!completed) {
            mainHandler.post {
                channelProvider()?.invokeMethod("onPhoneApprovalExpired", mapOf("approvalId" to approvalId))
            }
            return SafetyGate.ApprovalChoice.CANCEL
        }
        return pending.choice.get()
    }
}
