package io.github.crashedsystem.agent_bridge.phone

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.provider.Settings
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.util.Calendar

data class AppEntry(
    val label: String,
    val packageName: String,
)

sealed class AppMatchResult {
    data class Found(val entry: AppEntry) : AppMatchResult()
    data class Ambiguous(val candidates: List<AppEntry>) : AppMatchResult()
    data object NotFound : AppMatchResult()
}

/**
 * Pure URL safety policy ported from `dsh-Go`'s `UrlPolicy`.
 */
object UrlPolicy {
    private const val MAX_URL_LENGTH = 4_000
    private val SCHEME_RE = Regex("""^([A-Za-z][A-Za-z0-9+.\-]*):""")
    private val BLOCKED_SCHEMES: Set<String> = setOf(
        "intent", "file", "content", "javascript", "data", "android-app",
        "about", "chrome", "jar", "vnd.youtube.launch",
    )

    fun validate(rawUrl: String): String? {
        val url = rawUrl.trim()
        if (url.isEmpty()) return "URL이 비어 있습니다."
        if (url.length > MAX_URL_LENGTH) return "URL 길이가 너무 깁니다(최대 ${MAX_URL_LENGTH}자)."
        if (url.any { it.isWhitespace() || it < ' ' }) return "URL에 공백 또는 제어 문자가 포함되어 있습니다."
        val m = SCHEME_RE.find(url) ?: return "URL에 유효한 스킴(https:// 등)이 없습니다."
        val scheme = m.groupValues[1].lowercase()
        if (scheme in BLOCKED_SCHEMES) return "보안 정책상 허용되지 않는 URL 스킴입니다: $scheme:"
        return null
    }
}

/**
 * Pure app fuzzy matcher ported from `dsh-Go`'s `AppMatch.resolve`.
 */
object AppMatch {
    private fun norm(s: String): String = s.trim().lowercase().replace(" ", "")

    fun resolve(apps: List<AppEntry>, rawQuery: String): AppMatchResult {
        val q = rawQuery.trim()
        if (q.isEmpty()) return AppMatchResult.NotFound
        apps.firstOrNull { it.packageName.equals(q, ignoreCase = true) }?.let {
            return AppMatchResult.Found(it)
        }
        val nq = norm(q)
        val exactLabel = apps.filter { norm(it.label) == nq }
        if (exactLabel.size == 1) return AppMatchResult.Found(exactLabel[0])
        if (exactLabel.size > 1) return AppMatchResult.Ambiguous(exactLabel.take(8))

        val partial = apps.filter { entry ->
            val nl = norm(entry.label)
            nl.contains(nq) ||
                entry.packageName.lowercase().contains(nq) ||
                (nq.length >= 2 && nl.length >= 2 && nq.contains(nl))
        }
        return when (partial.size) {
            0 -> AppMatchResult.NotFound
            1 -> AppMatchResult.Found(partial[0])
            else -> AppMatchResult.Ambiguous(partial.take(8))
        }
    }
}

/**
 * Cached launchable app catalog (30s TTL, max 150) and direct Android system intent dispatcher
 * ported from `ccch1mneyyy/dsh-Go`'s `SystemActions.kt` + `SystemApi.kt`.
 */
class SystemActions(
    private val appContext: Context,
    private val safetyGate: SafetyGate,
) {
    companion object {
        const val MAX_APPS = 150
        private const val APPS_CACHE_TTL_MS = 30_000L
        private val PHONE_NUMBER_RE = Regex("""^\+?[0-9][0-9 ()\-]{1,30}$""")

        /**
         * Safe system settings pages (explicitly excludes Accessibility, Developer options,
         * and App Permissions to preserve SafetyGate boundaries).
         */
        val SAFE_SETTINGS_PAGES: Map<String, String> = mapOf(
            "home" to Settings.ACTION_SETTINGS,
            "wifi" to Settings.ACTION_WIFI_SETTINGS,
            "bluetooth" to Settings.ACTION_BLUETOOTH_SETTINGS,
            "mobile_network" to Settings.ACTION_DATA_ROAMING_SETTINGS,
            "airplane" to Settings.ACTION_AIRPLANE_MODE_SETTINGS,
            "display" to Settings.ACTION_DISPLAY_SETTINGS,
            "sound" to Settings.ACTION_SOUND_SETTINGS,
            "battery" to Intent.ACTION_POWER_USAGE_SUMMARY,
            "location" to Settings.ACTION_LOCATION_SOURCE_SETTINGS,
            "date" to Settings.ACTION_DATE_SETTINGS,
            "language" to Settings.ACTION_LOCALE_SETTINGS,
            "storage" to Settings.ACTION_INTERNAL_STORAGE_SETTINGS,
            "nfc" to Settings.ACTION_NFC_SETTINGS,
            "app_notifications" to Settings.ACTION_APP_NOTIFICATION_SETTINGS,
        )
    }

    private data class AppsCache(val atMs: Long, val entries: List<AppEntry>)

    @Volatile
    private var cache: AppsCache? = null

    fun listInstalledApps(forceRefresh: Boolean = false): List<AppEntry> {
        val now = SystemClock.uptimeMillis()
        val existing = cache
        if (!forceRefresh && existing != null && (now - existing.atMs) < APPS_CACHE_TTL_MS) {
            return existing.entries
        }
        val pm = appContext.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = pm.queryIntentActivities(intent, 0)
        val byPkg = LinkedHashMap<String, AppEntry>(resolved.size)
        for (ri in resolved) {
            val pkg = ri.activityInfo?.packageName ?: continue
            if (safetyGate.isOwnPackage(pkg)) continue
            if (byPkg.containsKey(pkg)) continue
            val label = ri.loadLabel(pm).toString().trim().ifBlank { pkg }
            byPkg[pkg] = AppEntry(label = label, packageName = pkg)
        }
        val sorted = byPkg.values.sortedBy { it.label.lowercase() }
        cache = AppsCache(now, sorted)
        return sorted
    }

    fun resolveApp(query: String): AppMatchResult {
        val q = query.trim()
        if (q.isEmpty()) return AppMatchResult.NotFound
        val apps = listInstalledApps()
        val match = AppMatch.resolve(apps, q)
        if (match !is AppMatchResult.NotFound) return match
        // Direct package check fallback (e.g. newly installed app before cache expires)
        if (appContext.packageManager.getLaunchIntentForPackage(q) != null) {
            val fresh = listInstalledApps(forceRefresh = true)
            return AppMatch.resolve(fresh, q)
        }
        return AppMatchResult.NotFound
    }

    fun resolveAppLabel(pkg: String): String {
        if (pkg.isBlank()) return ""
        cache?.entries?.firstOrNull { it.packageName == pkg }?.let { return it.label }
        return try {
            val ai = appContext.packageManager.getApplicationInfo(pkg, 0)
            appContext.packageManager.getApplicationLabel(ai).toString()
        } catch (_: Throwable) {
            pkg
        }
    }

    fun openMainApp(pkg: String): Pair<Boolean, String> {
        val intent = appContext.packageManager.getLaunchIntentForPackage(pkg)
            ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ?: return Pair(false, "앱($pkg)의 실행 인텐트를 찾지 못했습니다.")
        return try {
            appContext.startActivity(intent)
            Pair(true, "메인 화면에서 앱을 열었습니다: ${resolveAppLabel(pkg)} ($pkg)")
        } catch (t: Throwable) {
            Pair(false, "앱 열기 실패: ${t.message}")
        }
    }

    fun openMainUrl(rawUrl: String): Pair<Boolean, String> {
        val err = UrlPolicy.validate(rawUrl)
        if (err != null) return Pair(false, err)
        val url = rawUrl.trim()
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                .addCategory(Intent.CATEGORY_BROWSABLE)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            intent.selector = null
            appContext.startActivity(intent)
            Pair(true, "메인 화면에서 URL을 열었습니다: $url")
        } catch (t: Throwable) {
            Pair(false, "URL 열기 실패: ${t.message}")
        }
    }

    /**
     * Executes direct Android system intents ("能办就别点界面" — alarm, timer, calendar,
     * dial, sms_draft, share, navigate, settings) without wasting UI clicks.
     */
    fun executeIntent(args: Map<String, Any?>): Pair<Boolean, String> {
        val kind = (args["kind"] as? String)?.trim()?.lowercase().orEmpty()
        return when (kind) {
            "alarm" -> handleAlarm(args)
            "timer" -> handleTimer(args)
            "calendar" -> handleCalendarInsert(args)
            "dial" -> handleDial(args)
            "sms_draft" -> handleSmsDraft(args)
            "share" -> handleShare(args)
            "navigate" -> handleNavigate(args)
            "settings" -> handleSettings(args)
            else -> Pair(false, "지원하지 않는 intent kind입니다: '$kind' (alarm/timer/calendar/dial/sms_draft/share/navigate/settings)")
        }
    }

    private fun handleAlarm(args: Map<String, Any?>): Pair<Boolean, String> {
        val hour = (args["hour"] as? Number)?.toInt()
            ?: return Pair(false, "alarm에는 hour(0..23)가 필요합니다.")
        val minute = (args["minute"] as? Number)?.toInt() ?: 0
        if (hour !in 0..23 || minute !in 0..59) {
            return Pair(false, "유효하지 않은 시각입니다: $hour:$minute")
        }
        val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(AlarmClock.EXTRA_HOUR, hour)
            putExtra(AlarmClock.EXTRA_MINUTES, minute)
            (args["message"] as? String)?.takeIf { it.isNotBlank() }?.let {
                putExtra(AlarmClock.EXTRA_MESSAGE, it.take(120))
            }
            val rawDays = args["days"] as? List<*>
            if (!rawDays.isNullOrEmpty()) {
                // ISO 1=Mon..7=Sun -> Calendar.DAY_OF_WEEK (1=Sun, 2=Mon..7=Sat)
                val calDays = ArrayList<Int>(rawDays.size)
                for (d in rawDays) {
                    val n = (d as? Number)?.toInt() ?: continue
                    if (n in 1..7) calDays.add((n % 7) + 1)
                }
                if (calDays.isNotEmpty()) putIntegerArrayListExtra(AlarmClock.EXTRA_DAYS, calDays)
            }
        }
        return startIntent(intent, "알람 설정 화면을 열었습니다 (%02d:%02d).".format(hour, minute))
    }

    private fun handleTimer(args: Map<String, Any?>): Pair<Boolean, String> {
        val seconds = (args["seconds"] as? Number)?.toInt()
            ?: return Pair(false, "timer에는 seconds(1..86400)가 필요합니다.")
        if (seconds !in 1..86_400) return Pair(false, "seconds 범위는 1..86400입니다.")
        val intent = Intent(AlarmClock.ACTION_SET_TIMER).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(AlarmClock.EXTRA_LENGTH, seconds)
            putExtra(AlarmClock.EXTRA_SKIP_UI, false)
            (args["message"] as? String)?.takeIf { it.isNotBlank() }?.let {
                putExtra(AlarmClock.EXTRA_MESSAGE, it.take(120))
            }
        }
        return startIntent(intent, "타이머(${seconds}초) 인텐트를 실행했습니다.")
    }

    private fun handleCalendarInsert(args: Map<String, Any?>): Pair<Boolean, String> {
        val title = (args["title"] as? String)?.trim().orEmpty()
        val beginRaw = (args["begin"] as? String)?.trim().orEmpty()
        if (title.isEmpty() || beginRaw.isEmpty()) {
            return Pair(false, "calendar에는 title과 begin(YYYY-MM-DD 또는 YYYY-MM-DDTHH:MM)이 필요합니다.")
        }
        val (beginMs, dateOnly) = parseIsoMillis(beginRaw)
            ?: return Pair(false, "begin 시간 형식을 해석할 수 없습니다: $beginRaw")
        val allDay = (args["all_day"] as? Boolean) ?: dateOnly
        val endRaw = (args["end"] as? String)?.trim().orEmpty()
        val endMs = if (endRaw.isNotEmpty()) {
            parseIsoMillis(endRaw)?.first ?: (beginMs + if (allDay) 86_400_000L else 3_600_000L)
        } else {
            beginMs + if (allDay) 86_400_000L else 3_600_000L
        }
        val intent = Intent(Intent.ACTION_INSERT).apply {
            data = CalendarContract.Events.CONTENT_URI
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(CalendarContract.Events.TITLE, title)
            putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, beginMs)
            putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endMs)
            putExtra(CalendarContract.EXTRA_EVENT_ALL_DAY, allDay)
            (args["location"] as? String)?.takeIf { it.isNotBlank() }?.let {
                putExtra(CalendarContract.Events.EVENT_LOCATION, it)
            }
            (args["description"] as? String)?.takeIf { it.isNotBlank() }?.let {
                putExtra(CalendarContract.Events.DESCRIPTION, it)
            }
        }
        return startIntent(intent, "캘린더 일정 추가 화면을 열었습니다: $title")
    }

    private fun handleDial(args: Map<String, Any?>): Pair<Boolean, String> {
        val number = (args["number"] as? String)?.trim().orEmpty()
        if (!PHONE_NUMBER_RE.matches(number)) {
            return Pair(false, "유효한 전화번호가 아닙니다(특수코드 */# 차단): $number")
        }
        val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:${Uri.encode(number)}")).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return startIntent(intent, "전화 다이얼러를 열었습니다: $number")
    }

    private fun handleSmsDraft(args: Map<String, Any?>): Pair<Boolean, String> {
        val number = (args["number"] as? String)?.trim().orEmpty()
        if (!PHONE_NUMBER_RE.matches(number)) {
            return Pair(false, "유효한 수신 번호가 아닙니다: $number")
        }
        val text = (args["text"] as? String).orEmpty()
        val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:${Uri.encode(number)}")).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra("sms_body", text)
        }
        return startIntent(intent, "문자 작성 초안 화면을 열었습니다: $number")
    }

    private fun handleShare(args: Map<String, Any?>): Pair<Boolean, String> {
        val text = (args["text"] as? String)?.trim().orEmpty()
        if (text.isEmpty()) return Pair(false, "share에는 text가 필요합니다.")
        val base = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        val targetApp = (args["app"] as? String)?.trim().orEmpty()
        val intent = if (targetApp.isNotEmpty()) {
            val match = resolveApp(targetApp)
            val pkg = (match as? AppMatchResult.Found)?.entry?.packageName
            if (pkg != null) base.setPackage(pkg).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            else Intent.createChooser(base, "공유").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        } else {
            Intent.createChooser(base, "공유").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return startIntent(intent, "공유 시트를 열었습니다.")
    }

    private fun handleNavigate(args: Map<String, Any?>): Pair<Boolean, String> {
        val dest = (args["destination"] as? String)?.trim().orEmpty()
        val lat = (args["lat"] as? Number)?.toDouble()
        val lng = (args["lng"] as? Number)?.toDouble()
        if (dest.isEmpty() && (lat == null || lng == null)) {
            return Pair(false, "navigate에는 destination 또는 lat/lng가 필요합니다.")
        }
        val geoUri = if (lat != null && lng != null) {
            if (dest.isNotEmpty()) "geo:$lat,$lng?q=$lat,$lng(${Uri.encode(dest)})"
            else "geo:$lat,$lng?q=$lat,$lng"
        } else {
            "geo:0,0?q=${Uri.encode(dest)}"
        }
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(geoUri)).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return startIntent(intent, "지도 내비게이션을 열었습니다: ${dest.ifBlank { "$lat,$lng" }}")
    }

    private fun handleSettings(args: Map<String, Any?>): Pair<Boolean, String> {
        val page = (args["page"] as? String)?.trim()?.lowercase().orEmpty().ifEmpty { "home" }
        val action = SAFE_SETTINGS_PAGES[page]
            ?: return Pair(false, "허용되지 않거나 알 수 없는 설정 페이지입니다: $page (가능: ${SAFE_SETTINGS_PAGES.keys.joinToString(", ")})")
        val intent = Intent(action).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (page == "app_notifications") {
                val targetApp = (args["app"] as? String)?.trim().orEmpty()
                val pkg = if (targetApp.isNotEmpty()) {
                    (resolveApp(targetApp) as? AppMatchResult.Found)?.entry?.packageName ?: targetApp
                } else {
                    appContext.packageName
                }
                putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
            }
        }
        return startIntent(intent, "설정 페이지($page)를 열었습니다.")
    }

    private fun startIntent(intent: Intent, okMessage: String): Pair<Boolean, String> = try {
        appContext.startActivity(intent)
        Pair(true, okMessage)
    } catch (t: Throwable) {
        Pair(false, "시스템 인텐트 실행 실패: ${t.message}")
    }

    private fun parseIsoMillis(raw: String): Pair<Long, Boolean>? {
        val zone = ZoneId.systemDefault()
        runCatching { return Pair(OffsetDateTime.parse(raw).toInstant().toEpochMilli(), false) }
        runCatching { return Pair(LocalDateTime.parse(raw).atZone(zone).toInstant().toEpochMilli(), false) }
        runCatching { return Pair(LocalDate.parse(raw).atStartOfDay(zone).toInstant().toEpochMilli(), true) }
        return null
    }
}
