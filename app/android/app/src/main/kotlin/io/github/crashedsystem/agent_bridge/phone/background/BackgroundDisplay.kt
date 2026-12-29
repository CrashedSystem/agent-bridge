package io.github.crashedsystem.agent_bridge.phone.background

import android.content.Context
import android.os.Bundle
import android.os.SystemClock
import android.util.Base64
import android.view.KeyEvent
import io.github.crashedsystem.agent_bridge.phone.AppMatchResult
import io.github.crashedsystem.agent_bridge.phone.CollectedItems
import io.github.crashedsystem.agent_bridge.phone.FormattedElement
import io.github.crashedsystem.agent_bridge.phone.FormattedScreen
import io.github.crashedsystem.agent_bridge.phone.SafetyGate
import io.github.crashedsystem.agent_bridge.phone.ScreenFormat
import io.github.crashedsystem.agent_bridge.phone.SystemActions
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

data class PhoneToolResult(
    val ok: Boolean,
    val text: String,
    val screenId: String? = null,
    val packageName: String? = null,
    val errorCode: String? = null,
    val handoffRequired: Boolean = false,
    val observationToken: String? = null,
    val imageBase64: String? = null,
    val imageMimeType: String? = null,
) {
    fun toMap(): Map<String, Any?> = buildMap {
        put("ok", ok)
        put("text", text)
        if (screenId != null) put("screen", screenId)
        if (packageName != null) put("package", packageName)
        if (errorCode != null) put("error", errorCode)
        if (handoffRequired) put("handoffRequired", true)
        if (observationToken != null) put("observation", observationToken)
        if (imageBase64 != null) put("imageBase64", imageBase64)
        if (imageMimeType != null) put("imageMimeType", imageMimeType)
    }
}

/**
 * High-speed app-process driver ported from `ccch1mneyyy/dsh-Go`'s `BackgroundDisplay` + `PhoneCore`:
 * - Single-RPC actions (`OP_LAUNCH`/`OP_TAP`/`OP_TEXT`/`OP_SCROLL`/`OP_KEY`/`OP_COORDINATE` all
 *   verify targets and return the refreshed screen in ONE Binder round-trip).
 * - 30s cached app catalog + fuzzy `AppMatch` + direct system `intent` shortcuts via [SystemActions].
 * - `collect` auto-scroll deduplicator (up to 30 pages / 16KB).
 * - Exact screenshot pixel coordinates (`W×H`) for `tap_xy` with 90s/30s single-use receipts.
 * - Full `run` batch executor supporting numbered & literal selectors, `expect`/`wait.until` polling,
 *   and `optional` steps without redundant screen reads.
 */
class BackgroundDisplay(
    private val appContext: Context,
    val control: BackgroundControl,
    val safetyGate: SafetyGate,
    private val owner: String = "turn_${UUID.randomUUID().toString().take(8)}",
) {
    private data class Observation(
        val token: String,
        val screenId: String,
        val packageName: String,
        val width: Int,
        val height: Int,
        val expiresAtMs: Long,
        var used: Boolean = false,
    )

    private val systemActions = SystemActions(appContext, safetyGate)
    private val lock = Any()
    private val screenSeq = AtomicInteger(0)
    private var latestScreen: FormattedScreen? = null
    private var previousDiffKeys: Set<String> = emptySet()
    private var latestObservation: Observation? = null
    private var viewportWidth: Int = Proto.DEFAULT_PORTRAIT_WIDTH
    private var viewportHeight: Int = Proto.DEFAULT_PORTRAIT_HEIGHT

    init {
        control.addAbortListener {
            synchronized(lock) {
                latestScreen = null
                previousDiffKeys = emptySet()
                latestObservation = null
            }
        }
    }

    /**
     * Dispatches any of the 12 fixed tools from [PhoneToolCatalog].
     */
    fun invokeTool(name: String, args: Map<String, Any?>): PhoneToolResult {
        return when (name) {
            "apps" -> listApps(asString(args["query"]))
            "open" -> openApp(
                app = asString(args["app"]),
                url = asString(args["url"]),
                background = asBool(args["background"], default = true),
            )
            "intent" -> executeSystemIntent(args)
            "screen" -> {
                val explicitImage = args["image"] as? Boolean
                readScreen(
                    includeImage = explicitImage ?: false,
                    automaticImageOnPoorTree = (explicitImage == null),
                    detail = asBool(args["detail"], default = false),
                )
            }
            "collect" -> collectList(
                screen = asString(args["screen"]),
                listId = asInt(args["list"] ?: args["id"]),
                maxPages = asInt(args["max_pages"]) ?: 10,
                until = asString(args["until"]),
            )
            "tap" -> tap(
                screen = asString(args["screen"]),
                id = asInt(args["id"]),
                text = asString(args["text"]),
                longPress = asBool(args["long"], default = false),
            )
            "type" -> typeText(
                screen = asString(args["screen"]),
                id = asInt(args["id"]),
                targetText = asString(args["target_text"]),
                text = (args["text"] as? String) ?: "",
                submit = asBool(args["submit"], default = false),
            )
            "scroll" -> scroll(
                screen = asString(args["screen"]),
                id = asInt(args["id"]),
                text = asString(args["text"]),
                direction = asString(args["direction"]) ?: asString(args["dir"]) ?: "down",
            )
            "key" -> pressKey(
                screen = asString(args["screen"]),
                keyName = asString(args["key"]) ?: "back",
            )
            "run" -> runBatch(
                screen = asString(args["screen"]),
                rawSteps = args["steps"] as? List<*>,
            )
            "tap_xy" -> tapXy(
                observation = asString(args["observation"]),
                x = asFloat(args["x"]),
                y = asFloat(args["y"]),
                action = asString(args["action"]) ?: if (asBool(args["long"], false)) "long" else "tap",
                x2 = asFloat(args["x2"]),
                y2 = asFloat(args["y2"]),
                durationMs = asLong(args["duration_ms"]) ?: 400L,
            )
            "handoff" -> handoff(
                reason = asString(args["reason"]) ?: "사용자 확인이 필요합니다.",
                app = asString(args["app"]),
            )
            else -> PhoneToolResult(
                ok = false,
                text = "알 수 없는 도구입니다: $name",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }
    }

    fun listApps(query: String?): PhoneToolResult {
        val all = systemActions.listInstalledApps()
        val q = query?.trim()?.lowercase().orEmpty()
        val lines = all.mapNotNull { entry ->
            if (q.isNotEmpty() &&
                !entry.label.lowercase().contains(q) &&
                !entry.packageName.lowercase().contains(q)
            ) {
                return@mapNotNull null
            }
            val blockedTag = if (safetyGate.isDeniedFinanceOrVaultPackage(entry.packageName) ||
                safetyGate.isProtectedSystemPackage(entry.packageName)
            ) {
                " [차단됨]"
            } else {
                ""
            }
            "${entry.label} · ${entry.packageName}$blockedTag"
        }.take(SystemActions.MAX_APPS)

        val body = if (lines.isEmpty()) {
            "조건에 맞는 설치된 앱을 찾지 못했습니다."
        } else {
            "설치된 실행 가능 앱 (${lines.size}개):\n" + lines.joinToString("\n")
        }
        return PhoneToolResult(ok = true, text = body)
    }

    fun executeSystemIntent(args: Map<String, Any?>): PhoneToolResult {
        val (ok, msg) = systemActions.executeIntent(args)
        return PhoneToolResult(
            ok = ok,
            text = msg,
            errorCode = if (ok) null else Proto.ERROR.INVALID_ARGUMENT,
        )
    }

    fun openApp(app: String?, url: String?, background: Boolean = true): PhoneToolResult {
        val cleanUrl = url?.trim().orEmpty()
        val cleanApp = app?.trim().orEmpty()

        if (cleanUrl.isNotEmpty()) {
            if (background) {
                return PhoneToolResult(
                    ok = false,
                    text = "url은 백그라운드 가상 디스플레이에서 열 수 없습니다. open(url=..., background=false)로 메인 화면에서 여세요.",
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
            }
            val (ok, msg) = systemActions.openMainUrl(cleanUrl)
            return PhoneToolResult(ok = ok, text = msg, errorCode = if (ok) null else Proto.ERROR.NOT_LAUNCHABLE)
        }

        if (cleanApp.isEmpty()) {
            return PhoneToolResult(
                ok = false,
                text = "open에는 app 또는 url 중 하나가 필요합니다.",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }

        val resolvedPkg = when (val match = systemActions.resolveApp(cleanApp)) {
            is AppMatchResult.Found -> match.entry.packageName
            is AppMatchResult.Ambiguous -> {
                val list = match.candidates.joinToString("\n") { " - ${it.label} · ${it.packageName}" }
                return PhoneToolResult(
                    ok = false,
                    text = "'$cleanApp'과 일치하는 앱이 여러 개입니다. 정확한 패키지명으로 다시 호출하세요:\n$list",
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
            }
            AppMatchResult.NotFound -> {
                return PhoneToolResult(
                    ok = false,
                    text = "앱을 찾지 못했습니다('$cleanApp'). 먼저 apps()로 정확한 패키지명을 확인하세요.",
                    errorCode = Proto.ERROR.NOT_LAUNCHABLE,
                )
            }
        }

        val verdict = safetyGate.enforce(
            verdict = safetyGate.checkPackageAccess(resolvedPkg, forOpen = true),
            action = "open",
            packageName = resolvedPkg,
        )
        if (!verdict.allowed) {
            return PhoneToolResult(
                ok = false,
                text = verdict.reason,
                packageName = resolvedPkg,
                errorCode = Proto.ERROR.SECURE_WINDOW,
                handoffRequired = true,
            )
        }

        if (!background) {
            val (ok, msg) = systemActions.openMainApp(resolvedPkg)
            return PhoneToolResult(
                ok = ok,
                text = msg,
                packageName = resolvedPkg,
                errorCode = if (ok) null else Proto.ERROR.NOT_LAUNCHABLE,
            )
        }

        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val launchRes = try {
            control.send(Proto.OP.LAUNCH, owner) {
                putString(Proto.KEY.PACKAGE, resolvedPkg)
                putInt(Proto.KEY.WIDTH, viewportWidth)
                putInt(Proto.KEY.HEIGHT, viewportHeight)
                putInt(Proto.KEY.DENSITY_DPI, Proto.DEFAULT_DENSITY_DPI)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        }
        if (!launchRes.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(launchRes)
        }

        // Core's OP_LAUNCH already returns ELEMENTS in the same RPC (zero extra OP_READ round-trip!).
        return if (launchRes.containsKey(Proto.KEY.ELEMENTS)) {
            publishScreenBundle(launchRes, includeImage = false, detail = false)
        } else {
            readScreen(includeImage = false)
        }
    }

    fun readScreen(
        includeImage: Boolean = false,
        automaticImageOnPoorTree: Boolean = false,
        detail: Boolean = false,
    ): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val res = try {
            control.send(Proto.OP.READ, owner) {
                putBoolean(Proto.KEY.INCLUDE_IMAGE, includeImage)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        val result = publishScreenBundle(res, includeImage = includeImage, detail = detail)
        // dsh-Go pattern: if `image` was omitted and the tree is poor (<5 text nodes), automatically
        // capture a JPEG screenshot once so vision models don't waste an extra round-trip.
        if (result.ok && automaticImageOnPoorTree && !includeImage) {
            val cur = synchronized(lock) { latestScreen }
            if (cur != null && cur.poorTree && !cur.containsMaskedFinancialId) {
                val imgRes = try {
                    control.send(Proto.OP.READ, owner) {
                        putBoolean(Proto.KEY.INCLUDE_IMAGE, true)
                    }
                } catch (_: Throwable) {
                    null
                }
                if (imgRes != null && imgRes.getBoolean(Proto.KEY.OK, false)) {
                    return publishScreenBundle(imgRes, includeImage = true, detail = detail)
                }
            }
        }
        return result
    }

    /**
     * Auto-scrolls a list (or the full screen) up to [maxPages] (1..30) collecting deduplicated
     * readable rows (ported from `dsh-Go`'s `collect` tool).
     */
    fun collectList(
        screen: String?,
        listId: Int?,
        maxPages: Int = 10,
        until: String? = null,
    ): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        var snapshot = requireCurrentSnapshot(screen) ?: run {
            val fresh = readScreen(includeImage = false)
            if (!fresh.ok) return fresh
            synchronized(lock) { latestScreen } ?: return fresh
        }

        val pages = maxPages.coerceIn(1, BackgroundPolicy.MAX_COLLECT_PAGES)
        val stopSub = until?.trim().orEmpty()
        val collected = CollectedItems(BackgroundPolicy.MAX_COLLECT_CHARS)
        val container = if (listId != null) snapshot.elements.firstOrNull { it.id == listId }?.node else null
        val (x1, y1, x2, y2) = computeScrollCoords(container, "down")

        var pagesRead = 0
        var emptyStreak = 0
        var stopReason = "max_pages"

        for (page in 1..pages) {
            pagesRead = page
            var added = 0
            for (el in snapshot.elements) {
                if (el.isList) continue
                if (container != null && !isInsideBounds(el.node, container)) continue
                val line = el.label.trim()
                if (line.isNotEmpty() && collected.add(line)) {
                    added++
                }
                if (stopSub.isNotEmpty() && line.contains(stopSub, ignoreCase = true)) {
                    stopReason = "until_matched"
                }
            }
            if (stopReason == "until_matched" || collected.isFull()) break
            if (added == 0) {
                emptyStreak++
                if (emptyStreak >= 2) {
                    stopReason = "end_of_list"
                    break
                }
            } else {
                emptyStreak = 0
            }
            if (page == pages) break

            val scrollRes = try {
                safetyGate.setInjectionInProgress(true)
                control.send(Proto.OP.SCROLL, owner) {
                    putFloat(Proto.KEY.X1, x1)
                    putFloat(Proto.KEY.Y1, y1)
                    putFloat(Proto.KEY.X2, x2)
                    putFloat(Proto.KEY.Y2, y2)
                    putLong(Proto.KEY.DURATION_MS, 360L)
                    putLong(Proto.KEY.SETTLE_MS, 200L)
                }
            } catch (fault: PrivilegedFault) {
                return faultResult(fault)
            } finally {
                safetyGate.setInjectionInProgress(false)
            }
            if (!scrollRes.getBoolean(Proto.KEY.OK, false)) {
                return bundleErrorResult(scrollRes)
            }
            val nextRes = publishScreenBundle(scrollRes, includeImage = false, detail = false)
            if (!nextRes.ok) return nextRes
            snapshot = synchronized(lock) { latestScreen } ?: break
        }

        val entries = collected.entries()
        val body = buildString {
            append("수집 완료 (${entries.size}개 항목 · ${pagesRead}페이지 · 종료: $stopReason)\n")
            for ((i, item) in entries.withIndex()) {
                append("${i + 1}. $item\n")
            }
            append("\n현재 화면:\n").append(snapshot.text)
        }
        return PhoneToolResult(
            ok = true,
            text = body.trimEnd(),
            screenId = snapshot.screenId,
            packageName = snapshot.packageName,
        )
    }

    fun tap(screen: String?, id: Int?, text: String?, longPress: Boolean = false): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val snapshot = requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        val target = resolveElement(snapshot, id, text)
            ?: return PhoneToolResult(
                ok = false,
                text = "화면 ${snapshot.screenId}에서 대상 요소(id=$id, text=$text)를 찾지 못했습니다.",
                screenId = snapshot.screenId,
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )

        val verdict = safetyGate.enforce(
            verdict = safetyGate.checkTap(snapshot.packageName, target.label, target.node),
            action = if (longPress) "long_tap" else "tap",
            packageName = snapshot.packageName,
        )
        if (!verdict.allowed) {
            return PhoneToolResult(
                ok = false,
                text = verdict.reason,
                screenId = snapshot.screenId,
                packageName = snapshot.packageName,
                handoffRequired = true,
            )
        }

        // Single-RPC: Core verifies target fingerprint, injects touch, settles, and returns refreshed screen!
        val tapRes = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.TAP, owner) {
                putFloat(Proto.KEY.X, target.fingerprint.centerX())
                putFloat(Proto.KEY.Y, target.fingerprint.centerY())
                putBoolean(Proto.KEY.LONG, longPress)
                putLong(Proto.KEY.DEADLINE_MS, System.currentTimeMillis() + 5_000L)
                putLong(Proto.KEY.SETTLE_MS, 180L)
                packTargetExpectation(this, target)
            }
        } catch (fault: PrivilegedFault) {
            // Hard rule: NEVER auto-retry uncertain input.
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }

        if (!tapRes.getBoolean(Proto.KEY.OK, false)) {
            if (tapRes.getString(Proto.KEY.ERROR) == Proto.ERROR.TARGET_MATCH_REFUSED &&
                tapRes.containsKey(Proto.KEY.ELEMENTS)
            ) {
                val updated = publishScreenBundle(tapRes, includeImage = false, detail = false)
                return updated.copy(
                    ok = false,
                    errorCode = Proto.ERROR.TARGET_MATCH_REFUSED,
                    text = "화면이 변경되어 요소 [${target.id}] '${target.label}'의 위치/상태가 달라졌습니다. 최신 화면을 확인하세요:\n${updated.text}",
                )
            }
            return bundleErrorResult(tapRes)
        }

        return if (tapRes.containsKey(Proto.KEY.ELEMENTS)) {
            publishScreenBundle(tapRes, includeImage = false, detail = false)
        } else {
            readScreen(includeImage = false)
        }
    }

    fun typeText(
        screen: String?,
        id: Int?,
        targetText: String? = null,
        text: String,
        submit: Boolean = false,
    ): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val snapshot = requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        val target = when {
            id != null -> snapshot.elements.firstOrNull { it.id == id }
                ?: return PhoneToolResult(
                    ok = false,
                    text = "화면 ${snapshot.screenId}에서 입력창 [$id]을 찾지 못했습니다.",
                    screenId = snapshot.screenId,
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
            !targetText.isNullOrBlank() -> resolveElement(snapshot, null, targetText)
                ?: return PhoneToolResult(
                    ok = false,
                    text = "화면 ${snapshot.screenId}에서 입력창 '$targetText'을 찾지 못했습니다.",
                    screenId = snapshot.screenId,
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
            else -> snapshot.elements.firstOrNull { it.node.editable && it.node.focused }
                ?: snapshot.elements.firstOrNull { it.node.editable }
        }

        val verdict = safetyGate.enforce(
            verdict = safetyGate.checkType(snapshot.packageName, target?.node, submit),
            action = "type",
            packageName = snapshot.packageName,
        )
        if (!verdict.allowed) {
            return PhoneToolResult(
                ok = false,
                text = verdict.reason,
                screenId = snapshot.screenId,
                packageName = snapshot.packageName,
                handoffRequired = true,
            )
        }

        // Single-transaction OP_TEXT: locate + focus + ACTION_SET_TEXT + readback poll + ACTION_IME_ENTER + post-read!
        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.TEXT, owner) {
                putString(Proto.KEY.TEXT, text)
                putBoolean(Proto.KEY.SUBMIT, submit)
                putLong(Proto.KEY.SETTLE_MS, 180L)
                if (target != null) {
                    packTargetExpectation(this, target)
                }
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }

        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        val out = if (res.containsKey(Proto.KEY.ELEMENTS)) {
            publishScreenBundle(res, includeImage = false, detail = false)
        } else {
            readScreen(includeImage = false)
        }
        val readback = res.getString(Proto.KEY.READBACK_TEXT).orEmpty()
        return if (out.ok && readback.isNotEmpty()) {
            out.copy(text = "입력 완료(\"${ScreenFormat.maskSensitiveText(readback)}\")\n${out.text}")
        } else {
            out
        }
    }

    fun scroll(screen: String?, id: Int?, text: String? = null, direction: String): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val snapshot = requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        val pkgVerdict = safetyGate.checkPackageAccess(snapshot.packageName, forOpen = false)
        if (pkgVerdict.blocked) {
            return PhoneToolResult(ok = false, text = pkgVerdict.reason, handoffRequired = true)
        }

        val container = when {
            id != null -> snapshot.elements.firstOrNull { it.id == id }?.node
            !text.isNullOrBlank() -> resolveElement(snapshot, null, text)?.node
            else -> snapshot.elements.firstOrNull { it.isList }?.node
        }

        val dir = direction.trim().lowercase()
        if (dir !in setOf("up", "down", "left", "right")) {
            return PhoneToolResult(
                ok = false,
                text = "지원하지 않는 스크롤 방향입니다: $direction (up/down/left/right)",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }
        val (x1, y1, x2, y2) = computeScrollCoords(container, dir)

        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.SCROLL, owner) {
                putFloat(Proto.KEY.X1, x1)
                putFloat(Proto.KEY.Y1, y1)
                putFloat(Proto.KEY.X2, x2)
                putFloat(Proto.KEY.Y2, y2)
                putLong(Proto.KEY.DURATION_MS, 360L)
                putLong(Proto.KEY.SETTLE_MS, 180L)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        return if (res.containsKey(Proto.KEY.ELEMENTS)) {
            publishScreenBundle(res, includeImage = false, detail = false)
        } else {
            readScreen(includeImage = false)
        }
    }

    fun pressKey(screen: String?, keyName: String): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        if (!screen.isNullOrBlank()) {
            requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        }
        val keyCode = when (keyName.trim().lowercase()) {
            "back" -> KeyEvent.KEYCODE_BACK
            "home" -> KeyEvent.KEYCODE_HOME
            "recents" -> KeyEvent.KEYCODE_APP_SWITCH
            "notifications" -> KeyEvent.KEYCODE_NOTIFICATION
            "enter" -> KeyEvent.KEYCODE_ENTER
            else -> return PhoneToolResult(
                ok = false,
                text = "지원하지 않는 키입니다: $keyName (back / home / recents / notifications)",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }

        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.KEY, owner) {
                putInt(Proto.KEY.KEY_CODE, keyCode)
                putLong(Proto.KEY.SETTLE_MS, 180L)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        return if (res.containsKey(Proto.KEY.ELEMENTS)) {
            publishScreenBundle(res, includeImage = false, detail = false)
        } else {
            readScreen(includeImage = false)
        }
    }

    /**
     * One-shot coordinate tap/long-press/swipe using exact 0-based screenshot pixels (`W×H`)
     * from the latest `screen(image=true)` observation (ported from `dsh-Go`'s `BackgroundCoordinates`).
     */
    fun tapXy(
        observation: String?,
        x: Float?,
        y: Float?,
        action: String = "tap",
        x2: Float? = null,
        y2: Float? = null,
        durationMs: Long = 400L,
    ): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        if (observation.isNullOrBlank() || x == null || y == null) {
            return PhoneToolResult(
                ok = false,
                text = "tap_xy에는 observation, x, y가 필요합니다.",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }

        val obs: Observation = synchronized(lock) {
            val cur = latestObservation
            if (cur == null || (cur.token != observation && cur.screenId != observation) ||
                cur.used || System.currentTimeMillis() > cur.expiresAtMs
            ) {
                return PhoneToolResult(
                    ok = false,
                    text = "observation 토큰이 만료되었거나 이미 사용되었습니다. screen(image=true)로 새로 캡처하세요.",
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
            }
            if (x < 0f || x >= cur.width.toFloat() || y < 0f || y >= cur.height.toFloat()) {
                return PhoneToolResult(
                    ok = false,
                    text = "좌표 (${x.toInt()},${y.toInt()})가 스크린샷 범위(0..${cur.width - 1}, 0..${cur.height - 1})를 벗어났습니다.",
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
            }
            if (action.equals("swipe", ignoreCase = true)) {
                if (x2 == null || y2 == null || x2 < 0f || x2 >= cur.width.toFloat() || y2 < 0f || y2 >= cur.height.toFloat()) {
                    return PhoneToolResult(
                        ok = false,
                        text = "swipe에는 스크린샷 범위 내의 x2, y2 좌표가 필요합니다.",
                        errorCode = Proto.ERROR.INVALID_ARGUMENT,
                    )
                }
            }
            cur.used = true // Single-use enforcement
            cur
        }

        val verdict = safetyGate.enforce(
            verdict = safetyGate.checkRawCoordinateAction(obs.packageName, "$action(${x.toInt()},${y.toInt()})"),
            action = "tap_xy",
            packageName = obs.packageName,
        )
        if (!verdict.allowed) {
            return PhoneToolResult(ok = false, text = verdict.reason, packageName = obs.packageName, handoffRequired = true)
        }

        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.COORDINATE, owner) {
                putString(Proto.KEY.GESTURE, action.lowercase())
                putFloat(Proto.KEY.X, x)
                putFloat(Proto.KEY.Y, y)
                if (x2 != null) putFloat(Proto.KEY.X2, x2)
                if (y2 != null) putFloat(Proto.KEY.Y2, y2)
                putLong(Proto.KEY.DURATION_MS, durationMs.coerceIn(100L, 2_000L))
                putLong(Proto.KEY.DEADLINE_MS, System.currentTimeMillis() + 5_000L)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        return if (res.containsKey(Proto.KEY.ELEMENTS)) {
            publishScreenBundle(res, includeImage = false, detail = false)
        } else {
            readScreen(includeImage = false)
        }
    }

    /**
     * Full `dsh-Go`-style batch plan executor supporting up to 30 steps:
     * - Verbs (`do` or `op`): `open`, `tap`, `type`, `scroll`, `key`, `wait`, `collect`, `read`
     * - Selectors (`on` or flat `id`/`text`): numbered `{screen, id}` OR literal `{text, desc, view_id, role, index}`
     * - Conditions (`expect` / `until`): `exists`, `gone`, `app`, `changed`, `text_equals`, `any`, `all`
     * - Modifiers: `optional: true`, `timeout_ms` (default 3000ms for expect, 8000ms for wait)
     */
    fun runBatch(screen: String?, rawSteps: List<*>?): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        if (rawSteps.isNullOrEmpty()) {
            return PhoneToolResult(ok = false, text = "steps 목록이 비어 있습니다.", errorCode = Proto.ERROR.INVALID_ARGUMENT)
        }
        if (rawSteps.size > BackgroundPolicy.MAX_RUN_STEPS) {
            return PhoneToolResult(
                ok = false,
                text = "run은 최대 ${BackgroundPolicy.MAX_RUN_STEPS}개 스텝까지만 지원합니다.",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }

        var currentScreenId = screen?.takeIf { it.startsWith("b") || it.startsWith("s") }
            ?: synchronized(lock) { latestScreen?.screenId }
        var lastResult: PhoneToolResult? = null
        var completed = 0
        val notes = ArrayList<String>()

        for ((idx, item) in rawSteps.withIndex()) {
            val step = (item as? Map<*, *>)?.entries?.associate { it.key.toString() to it.value }
                ?: return PhoneToolResult(ok = false, text = "스텝 #${idx + 1} 형식이 잘못되었습니다.")
            val prevScreen = synchronized(lock) { latestScreen }
            val op = (asString(step["do"]) ?: asString(step["op"])).orEmpty().lowercase()
            val optional = asBool(step["optional"], default = false)
            val onMap = (step["on"] as? Map<*, *>)?.entries?.associate { it.key.toString() to it.value }

            val res: PhoneToolResult = when (op) {
                "read" -> readScreen(includeImage = false)
                "open" -> openApp(
                    app = asString(step["app"]),
                    url = asString(step["url"]),
                    background = asBool(step["background"], default = true),
                )
                "tap" -> {
                    val target = resolveStepSelector(prevScreen, onMap, asInt(step["id"]), asString(step["text"]))
                    if (target == null) {
                        if (optional) {
                            notes.add("스텝 #${idx + 1}(optional tap) 대상 없음 → 건너뜀")
                            completed++
                            continue
                        }
                        PhoneToolResult(
                            ok = false,
                            text = "스텝 #${idx + 1} tap 대상을 찾지 못했습니다.",
                            screenId = currentScreenId,
                            errorCode = Proto.ERROR.INVALID_ARGUMENT,
                        )
                    } else {
                        tap(
                            screen = currentScreenId,
                            id = target.id,
                            text = null,
                            longPress = asBool(step["long"], default = false),
                        )
                    }
                }
                "type" -> {
                    val target = if (onMap != null || step["id"] != null || step["target_text"] != null) {
                        resolveStepSelector(prevScreen, onMap, asInt(step["id"]), asString(step["target_text"]))
                    } else {
                        null
                    }
                    if ((onMap != null || step["id"] != null || step["target_text"] != null) && target == null) {
                        if (optional) {
                            notes.add("스텝 #${idx + 1}(optional type) 대상 없음 → 건너뜀")
                            completed++
                            continue
                        }
                        PhoneToolResult(
                            ok = false,
                            text = "스텝 #${idx + 1} type 입력창을 찾지 못했습니다.",
                            screenId = currentScreenId,
                            errorCode = Proto.ERROR.INVALID_ARGUMENT,
                        )
                    } else {
                        typeText(
                            screen = currentScreenId,
                            id = target?.id,
                            text = (step["text"] as? String) ?: "",
                            submit = asBool(step["submit"], default = false),
                        )
                    }
                }
                "scroll" -> {
                    val target = if (onMap != null || step["id"] != null || step["text"] != null) {
                        resolveStepSelector(prevScreen, onMap, asInt(step["id"]), asString(step["text"]))
                    } else {
                        null
                    }
                    scroll(
                        screen = currentScreenId,
                        id = target?.id,
                        direction = asString(step["dir"]) ?: asString(step["direction"]) ?: "down",
                    )
                }
                "key" -> pressKey(
                    screen = currentScreenId,
                    keyName = asString(step["key"]) ?: "back",
                )
                "collect" -> {
                    val target = if (onMap != null || step["list"] != null || step["id"] != null) {
                        resolveStepSelector(prevScreen, onMap, asInt(step["list"] ?: step["id"]), null)
                    } else {
                        null
                    }
                    val cRes = collectList(
                        screen = currentScreenId,
                        listId = target?.id,
                        maxPages = asInt(step["max_pages"]) ?: 10,
                        until = asString(step["until"]),
                    )
                    if (cRes.ok) notes.add(cRes.text.substringBefore("\n현재 화면:"))
                    cRes
                }
                "wait" -> {
                    val until = step["until"] as? Map<*, *>
                    if (until != null) {
                        val timeoutMs = (asLong(step["timeout_ms"]) ?: 8_000L).coerceIn(200L, 60_000L)
                        waitForCondition(until, prevScreen, timeoutMs)
                    } else {
                        val ms = (asLong(step["ms"]) ?: 400L).coerceIn(50L, 5_000L)
                        SystemClock.sleep(ms)
                        readScreen(includeImage = false)
                    }
                }
                else -> PhoneToolResult(ok = false, text = "스텝 #${idx + 1}: 지원하지 않는 op/do=$op")
            }

            if (!res.ok) {
                return res.copy(text = "배치 실행 스텝 #${idx + 1}에서 중단됨(완료 ${completed}스텝):\n${res.text}")
            }
            completed++
            currentScreenId = res.screenId ?: currentScreenId
            lastResult = res

            val expect = step["expect"] as? Map<*, *>
            if (expect != null) {
                val timeoutMs = (asLong(step["timeout_ms"]) ?: 3_000L).coerceIn(200L, 60_000L)
                val expectRes = waitForCondition(expect, prevScreen, timeoutMs)
                if (!expectRes.ok) {
                    return expectRes.copy(
                        ok = false,
                        text = "배치 실행 스텝 #${idx + 1} expect 불일치:\n${expectRes.text}",
                    )
                }
                currentScreenId = expectRes.screenId ?: currentScreenId
                lastResult = expectRes
            }
        }

        val finalRes = lastResult ?: readScreen(includeImage = false)
        val summary = buildString {
            append("완료 ${completed}스텝")
            if (notes.isNotEmpty()) {
                append('\n').append(notes.joinToString("\n"))
            }
            append("\n\n").append(finalRes.text)
        }
        return finalRes.copy(text = summary)
    }

    fun handoff(reason: String, app: String? = null): PhoneToolResult {
        var moved = false
        try {
            if (control.status().ready && control.activeOwnerCount() > 0) {
                val res = control.send(Proto.OP.HANDOFF_TO_MAIN, owner)
                moved = res.getBoolean("moved", false)
                control.releaseOwner(owner)
            } else if (!app.isNullOrBlank()) {
                val match = systemActions.resolveApp(app)
                if (match is AppMatchResult.Found) {
                    moved = systemActions.openMainApp(match.entry.packageName).first
                }
            }
        } catch (_: Throwable) {
        } finally {
            synchronized(lock) {
                latestScreen = null
                latestObservation = null
            }
        }
        val prefix = if (moved) "메인 화면으로 작업을 인계했습니다." else "사용자에게 작업을 인계합니다."
        return PhoneToolResult(
            ok = true,
            text = "$prefix\n사유: $reason",
            handoffRequired = true,
        )
    }

    /**
     * Called when an AI turn completes so per-turn SafetyGate waivers never leak to subsequent turns.
     */
    fun endTurn() {
        safetyGate.resetTurn()
    }

    fun release(): Boolean {
        synchronized(lock) {
            latestScreen = null
            previousDiffKeys = emptySet()
            latestObservation = null
        }
        safetyGate.resetTurn()
        return control.releaseOwner(owner)
    }

    private fun publishScreenBundle(res: Bundle, includeImage: Boolean, detail: Boolean): PhoneToolResult {
        val fgPkg = res.getString(Proto.KEY.FOREGROUND_PACKAGE).orEmpty()
        val pkgVerdict = safetyGate.checkPackageAccess(fgPkg, forOpen = false)
        if (pkgVerdict.blocked) {
            return PhoneToolResult(
                ok = false,
                text = pkgVerdict.reason,
                packageName = fgPkg,
                errorCode = Proto.ERROR.SECURE_WINDOW,
                handoffRequired = true,
            )
        }

        val w = res.getInt(Proto.KEY.WIDTH, viewportWidth).takeIf { it > 0 } ?: viewportWidth
        val h = res.getInt(Proto.KEY.HEIGHT, viewportHeight).takeIf { it > 0 } ?: viewportHeight

        @Suppress("DEPRECATION")
        val rawBundles = res.getParcelableArrayList<Bundle>(Proto.KEY.ELEMENTS) ?: arrayListOf()
        val nodes = rawBundles.map { RawUiNode.fromBundle(it) }
        val portrait = res.getBoolean(Proto.KEY.PORTRAIT, h >= w)
        val keyboardVisible = res.getBoolean(Proto.KEY.KEYBOARD_VISIBLE, false)
        val screenId = "b${screenSeq.incrementAndGet()}"
        val appLabel = systemActions.resolveAppLabel(fgPkg)

        val formatted: FormattedScreen
        var obsToken: String? = null
        var imgB64: String? = null
        var imgW = w
        var imgH = h
        synchronized(lock) {
            viewportWidth = w
            viewportHeight = h
            formatted = ScreenFormat.format(
                screenId = screenId,
                packageName = fgPkg,
                appLabel = appLabel,
                nodes = nodes,
                safetyGate = safetyGate,
                previousDiffKeys = previousDiffKeys,
                portrait = portrait,
                keyboardVisible = keyboardVisible,
                detail = detail,
            )
            previousDiffKeys = formatted.elements.filter { !it.isList }.map { it.fingerprint.diffKey() }.toSet()
            latestScreen = formatted

            val jpeg = if (includeImage && !formatted.containsMaskedFinancialId) res.getByteArray(Proto.KEY.JPEG) else null
            if (jpeg != null && jpeg.isNotEmpty()) {
                imgW = res.getInt(Proto.KEY.IMAGE_WIDTH, w).takeIf { it > 0 } ?: w
                imgH = res.getInt(Proto.KEY.IMAGE_HEIGHT, h).takeIf { it > 0 } ?: h
                imgB64 = Base64.encodeToString(jpeg, Base64.NO_WRAP)
                obsToken = screenId
                val ttlMs = if (formatted.poorTree) {
                    BackgroundPolicy.OBSERVATION_MIN_TTL_MS
                } else {
                    BackgroundPolicy.OBSERVATION_MAX_TTL_MS
                }
                latestObservation = Observation(
                    token = screenId,
                    screenId = screenId,
                    packageName = fgPkg,
                    width = imgW,
                    height = imgH,
                    expiresAtMs = System.currentTimeMillis() + ttlMs,
                )
            }
        }

        val finalText = if (imgB64 != null && obsToken != null) {
            "${formatted.text}\n[스크린샷 ${imgW}×${imgH}px · tap_xy는 이 스크린샷 픽셀 좌표(0..${imgW - 1}, 0..${imgH - 1})를 사용하세요 · observation=$obsToken]"
        } else {
            formatted.text
        }

        return PhoneToolResult(
            ok = true,
            text = finalText,
            screenId = formatted.screenId,
            packageName = fgPkg,
            observationToken = obsToken,
            imageBase64 = imgB64,
            imageMimeType = if (imgB64 != null) "image/jpeg" else null,
        )
    }

    private fun packTargetExpectation(bundle: Bundle, target: FormattedElement) {
        bundle.putBoolean(Proto.KEY.VERIFY_TARGET, true)
        bundle.putInt(Proto.KEY.EXPECT_WINDOW_ID, target.fingerprint.windowId)
        bundle.putInt(Proto.KEY.EXPECT_LEFT, target.fingerprint.left)
        bundle.putInt(Proto.KEY.EXPECT_TOP, target.fingerprint.top)
        bundle.putInt(Proto.KEY.EXPECT_RIGHT, target.fingerprint.right)
        bundle.putInt(Proto.KEY.EXPECT_BOTTOM, target.fingerprint.bottom)
        bundle.putString(Proto.KEY.EXPECT_VIEW_ID, target.fingerprint.viewId)
        bundle.putString(Proto.KEY.EXPECT_LABEL, target.fingerprint.label)
    }

    private fun computeScrollCoords(container: RawUiNode?, direction: String): List<Float> {
        val left = container?.left?.toFloat() ?: 0f
        val top = container?.top?.toFloat() ?: 0f
        val right = container?.right?.toFloat() ?: viewportWidth.toFloat()
        val bottom = container?.bottom?.toFloat() ?: viewportHeight.toFloat()
        val cx = (left + right) / 2f
        val cy = (top + bottom) / 2f
        val dx = (right - left) * 0.34f
        val dy = (bottom - top) * 0.34f
        return when (direction.lowercase()) {
            "up" -> listOf(cx, cy - dy, cx, cy + dy)
            "down" -> listOf(cx, cy + dy, cx, cy - dy)
            "left" -> listOf(cx - dx, cy, cx + dx, cy)
            "right" -> listOf(cx + dx, cy, cx - dx, cy)
            else -> listOf(cx, cy + dy, cx, cy - dy)
        }
    }

    private fun isInsideBounds(node: RawUiNode, container: RawUiNode): Boolean {
        val cx = node.centerX()
        val cy = node.centerY()
        return cx >= container.left && cx <= container.right && cy >= container.top && cy <= container.bottom
    }

    private fun waitForCondition(
        condition: Map<*, *>,
        prevScreen: FormattedScreen?,
        timeoutMs: Long,
    ): PhoneToolResult {
        val deadline = SystemClock.uptimeMillis() + timeoutMs
        var cur = synchronized(lock) { latestScreen }
        while (true) {
            if (cur != null) {
                val err = evaluateCondition(condition, prevScreen, cur)
                if (err == null) {
                    return PhoneToolResult(
                        ok = true,
                        text = cur.text,
                        screenId = cur.screenId,
                        packageName = cur.packageName,
                    )
                }
                val remaining = deadline - SystemClock.uptimeMillis()
                if (remaining <= 0L) {
                    return PhoneToolResult(
                        ok = false,
                        text = "조건 미충족($err):\n${cur.text}",
                        screenId = cur.screenId,
                        packageName = cur.packageName,
                    )
                }
                SystemClock.sleep(minOf(220L, remaining))
            }
            val fresh = readScreen(includeImage = false)
            if (!fresh.ok) return fresh
            cur = synchronized(lock) { latestScreen }
        }
    }

    internal fun evaluateCondition(
        condition: Map<*, *>,
        prev: FormattedScreen?,
        cur: FormattedScreen,
    ): String? {
        val exists = condition["exists"]
        if (exists != null) {
            val matched = when (exists) {
                is String -> cur.text.contains(exists, ignoreCase = true)
                is Map<*, *> -> matchLiteralSelector(cur, exists.entries.associate { it.key.toString() to it.value }) != null
                else -> false
            }
            if (!matched) return "exists 미발견"
        }
        val gone = condition["gone"]
        if (gone != null) {
            val stillThere = when (gone) {
                is String -> cur.text.contains(gone, ignoreCase = true)
                is Map<*, *> -> matchLiteralSelector(cur, gone.entries.associate { it.key.toString() to it.value }) != null
                else -> false
            }
            if (stillThere) return "gone 대상 여전히 존재"
        }
        val app = condition["app"] as? String
        if (!app.isNullOrBlank() && !cur.packageName.equals(app, ignoreCase = true) && !cur.text.contains(app, ignoreCase = true)) {
            return "app='$app' 불일치(현재=${cur.packageName})"
        }
        val changed = condition["changed"] as? Boolean
        if (changed == true && prev != null && prev.text == cur.text) {
            return "화면 변화 없음"
        }
        val textEquals = condition["text_equals"] as? Map<*, *>
        if (textEquals != null) {
            val expected = textEquals["text"] as? String ?: ""
            val onMap = (textEquals["on"] as? Map<*, *>)?.entries?.associate { it.key.toString() to it.value }
            val hit = if (onMap != null) matchLiteralSelector(cur, onMap) else null
            if (hit == null || !hit.label.equals(expected, ignoreCase = true)) {
                return "text_equals='$expected' 불일치"
            }
        }
        val anyList = condition["any"] as? List<*>
        if (!anyList.isNullOrEmpty()) {
            val ok = anyList.any { sub ->
                val m = sub as? Map<*, *> ?: return@any false
                evaluateCondition(m, prev, cur) == null
            }
            if (!ok) return "any 조건 모두 불일치"
        }
        val allList = condition["all"] as? List<*>
        if (!allList.isNullOrEmpty()) {
            for (sub in allList) {
                val m = sub as? Map<*, *> ?: continue
                val err = evaluateCondition(m, prev, cur)
                if (err != null) return err
            }
        }
        return null
    }

    private fun resolveStepSelector(
        snapshot: FormattedScreen?,
        onMap: Map<String, Any?>?,
        flatId: Int?,
        flatText: String?,
    ): FormattedElement? {
        if (snapshot == null) return null
        if (onMap != null) {
            val selId = asInt(onMap["id"])
            if (selId != null) {
                val selScreen = asString(onMap["screen"])
                if (!selScreen.isNullOrBlank() && selScreen != snapshot.screenId) return null
                return snapshot.elements.firstOrNull { it.id == selId }
            }
            return matchLiteralSelector(snapshot, onMap)
        }
        return resolveElement(snapshot, flatId, flatText)
    }

    internal fun matchLiteralSelector(snapshot: FormattedScreen, sel: Map<String, Any?>): FormattedElement? {
        val text = asString(sel["text"])?.trim().orEmpty()
        val desc = asString(sel["desc"])?.trim().orEmpty()
        val viewId = asString(sel["view_id"])?.trim().orEmpty()
        val role = asString(sel["role"])?.trim().orEmpty()
        val index = (asInt(sel["index"]) ?: 0).coerceAtLeast(0)
        if (text.isEmpty() && desc.isEmpty() && viewId.isEmpty() && role.isEmpty()) return null

        val matches = snapshot.elements.filter { el ->
            if (text.isNotEmpty() &&
                !el.label.contains(text, ignoreCase = true) &&
                !el.node.text.contains(text, ignoreCase = true)
            ) return@filter false
            if (desc.isNotEmpty() && !el.node.contentDescription.contains(desc, ignoreCase = true)) return@filter false
            if (viewId.isNotEmpty() && !el.node.viewId.contains(viewId, ignoreCase = true)) return@filter false
            if (role.isNotEmpty() && !el.role.equals(role, ignoreCase = true)) return@filter false
            true
        }
        return matches.getOrNull(index)
    }

    private fun checkReadyForBackground(): PhoneToolResult? {
        val st = control.status()
        if (!st.ready) {
            return PhoneToolResult(
                ok = false,
                text = "백그라운드 기기 제어를 사용할 수 없습니다: ${st.detail}\n" +
                    "(설정 → Shizuku 백그라운드 제어에서 권한을 승인한 뒤 다시 시도하세요.)",
                errorCode = Proto.ERROR.DISPLAY_UNSUPPORTED,
                handoffRequired = true,
            )
        }
        return null
    }

    private fun requireCurrentSnapshot(requestedScreen: String?): FormattedScreen? = synchronized(lock) {
        val cur = latestScreen ?: return null
        if (!requestedScreen.isNullOrBlank() && cur.screenId != requestedScreen) return null
        cur
    }

    private fun staleScreenResult(requested: String?): PhoneToolResult {
        val cur = synchronized(lock) { latestScreen?.screenId }
        return PhoneToolResult(
            ok = false,
            text = "화면 ID '${requested.orEmpty()}'가 최신 스냅샷(${cur ?: "없음"})과 일치하지 않습니다. screen()으로 최신 화면을 다시 조회하세요.",
            screenId = cur,
            errorCode = Proto.ERROR.INVALID_ARGUMENT,
        )
    }

    private fun resolveElement(snapshot: FormattedScreen, id: Int?, text: String?): FormattedElement? {
        if (id != null) {
            return snapshot.elements.firstOrNull { it.id == id }
        }
        if (!text.isNullOrBlank()) {
            val q = text.trim()
            return snapshot.elements.firstOrNull { it.label.equals(q, ignoreCase = true) }
                ?: snapshot.elements.firstOrNull { it.label.contains(q, ignoreCase = true) }
        }
        return null
    }

    private fun faultResult(fault: PrivilegedFault): PhoneToolResult = PhoneToolResult(
        ok = false,
        text = "기기 제어 오류(${fault.code}): ${fault.message}",
        errorCode = fault.code,
        handoffRequired = BackgroundPolicy.requiresImmediateHandoff(fault.code),
    )

    private fun bundleErrorResult(res: Bundle): PhoneToolResult {
        val code = res.getString(Proto.KEY.ERROR) ?: Proto.ERROR.INTERNAL_ERROR
        val msg = res.getString(Proto.KEY.MESSAGE) ?: code
        val handoffNeeded = BackgroundPolicy.requiresImmediateHandoff(code)
        val guidance = if (handoffNeeded) "\n보안/잠금 화면이므로 즉시 handoff()로 사용자에게 인계하세요." else ""
        return PhoneToolResult(
            ok = false,
            text = "기기 제어 오류($code): $msg$guidance",
            errorCode = code,
            handoffRequired = handoffNeeded,
        )
    }

    private fun asString(v: Any?): String? = when (v) {
        null -> null
        is String -> v
        else -> v.toString()
    }

    private fun asInt(v: Any?): Int? = when (v) {
        is Number -> v.toInt()
        is String -> v.trim().removePrefix("[").removeSuffix("]").toIntOrNull()
        else -> null
    }

    private fun asLong(v: Any?): Long? = when (v) {
        is Number -> v.toLong()
        is String -> v.trim().toLongOrNull()
        else -> null
    }

    private fun asFloat(v: Any?): Float? = when (v) {
        is Number -> v.toFloat()
        is String -> v.trim().toFloatOrNull()
        else -> null
    }

    private fun asBool(v: Any?, default: Boolean): Boolean = when (v) {
        is Boolean -> v
        is Number -> v.toInt() != 0
        is String -> when (v.trim().lowercase()) {
            "true", "1", "yes" -> true
            "false", "0", "no" -> false
            else -> default
        }
        else -> default
    }
}
