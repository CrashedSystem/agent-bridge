package io.github.crashedsystem.agent_bridge

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings

/**
 * Lightweight native Android notification manager for turn completions,
 * approval prompts, and errors (zero extra Flutter dependencies).
 */
object AgentNotifications {
    const val CHANNEL_TURNS = "agent_bridge.turns"
    const val CHANNEL_APPROVALS = "agent_bridge.approvals"

    const val EXTRA_NOTIF_ENGINE = "agent_bridge_notif_engine"
    const val EXTRA_NOTIF_SESSION_ID = "agent_bridge_notif_session_id"

    private const val ALERT_ID_BASE = 3000

    fun hasPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 33) return true
        return context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return

        val turnChannel = NotificationChannel(
            CHANNEL_TURNS,
            "에이전트 응답 완료",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "백그라운드에서 에이전트 응답이 완료되거나 오류가 발생했을 때 알립니다."
            enableVibration(true)
            setShowBadge(true)
        }

        val approvalChannel = NotificationChannel(
            CHANNEL_APPROVALS,
            "도구 실행 승인 요청",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "에이전트가 명령 실행이나 파일 수정 승인을 기다릴 때 즉시 알립니다."
            enableVibration(true)
            setShowBadge(true)
        }

        nm.createNotificationChannel(turnChannel)
        nm.createNotificationChannel(approvalChannel)
    }

    fun show(
        context: Context,
        id: Int,
        channelId: String,
        title: String,
        body: String,
        engine: String?,
        sessionId: String?
    ): Boolean {
        if (!hasPermission(context)) return false
        ensureChannels(context)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return false

        val safeId = ALERT_ID_BASE + (id and 0x0FFF)
        val launch = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (!engine.isNullOrEmpty()) putExtra(EXTRA_NOTIF_ENGINE, engine)
            if (!sessionId.isNullOrEmpty()) putExtra(EXTRA_NOTIF_SESSION_ID, sessionId)
        }
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
        val pi = PendingIntent.getActivity(context, safeId, launch, piFlags)

        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).apply {
                if (channelId == CHANNEL_APPROVALS) {
                    setPriority(Notification.PRIORITY_HIGH)
                }
            }
        }

        val notif = builder
            .setSmallIcon(R.drawable.ic_stat_agent)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setCategory(
                if (channelId == CHANNEL_APPROVALS) Notification.CATEGORY_MESSAGE
                else Notification.CATEGORY_STATUS
            )
            .setContentIntent(pi)
            .build()

        nm.notify(safeId, notif)
        return true
    }

    fun cancelAlerts(context: Context) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (Build.VERSION.SDK_INT >= 23) {
            for (n in nm.activeNotifications) {
                if (n.id >= ALERT_ID_BASE) {
                    nm.cancel(n.id)
                }
            }
        }
    }

    fun openSettings(context: Context): Boolean {
        return try {
            val intent = if (Build.VERSION.SDK_INT >= 26) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                }
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = android.net.Uri.parse("package:${context.packageName}")
                }
            }
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }
}
