package io.github.crashedsystem.agent_bridge.phone.background

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.util.Base64
import android.view.KeyEvent
import io.github.crashedsystem.agent_bridge.phone.FormattedElement
import io.github.crashedsystem.agent_bridge.phone.FormattedScreen
import io.github.crashedsystem.agent_bridge.phone.SafetyGate
import io.github.crashedsystem.agent_bridge.phone.ScreenFormat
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
 * App-process driver managing `b<n>` snapshots, element-index lookup, pre-action fingerprint
 * re-verification, one-time `tap_xy` observations, local `run` batching, and [SafetyGate] enforcement.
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
        val expiresAtMs: Long,
        var used: Boolean = false,
    )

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
     * Dispatches any of the 10 fixed tools from [PhoneToolCatalog].
     */
    fun invokeTool(name: String, args: Map<String, Any?>): PhoneToolResult {
        return when (name) {
            "apps" -> listApps(args["query"] as? String)
            "open" -> openApp(
                app = args["app"] as? String,
                url = args["url"] as? String,
                background = (args["background"] as? Boolean) ?: true,
            )
            "screen" -> readScreen(
                includeImage = (args["image"] as? Boolean) ?: false,
            )
            "tap" -> tap(
                screen = args["screen"] as? String,
                id = (args["id"] as? Number)?.toInt(),
                text = args["text"] as? String,
                longPress = (args["long"] as? Boolean) ?: false,
            )
            "type" -> typeText(
                screen = args["screen"] as? String,
                id = (args["id"] as? Number)?.toInt(),
                text = (args["text"] as? String) ?: "",
                submit = (args["submit"] as? Boolean) ?: false,
            )
            "scroll" -> scroll(
                screen = args["screen"] as? String,
                id = (args["id"] as? Number)?.toInt(),
                direction = (args["direction"] as? String) ?: "down",
            )
            "key" -> pressKey(
                screen = args["screen"] as? String,
                keyName = (args["key"] as? String) ?: "back",
            )
            "run" -> runBatch(
                screen = args["screen"] as? String,
                rawSteps = args["steps"] as? List<*>,
            )
            "tap_xy" -> tapXy(
                observation = args["observation"] as? String,
                x = (args["x"] as? Number)?.toFloat(),
                y = (args["y"] as? Number)?.toFloat(),
                action = (args["action"] as? String) ?: "tap",
                x2 = (args["x2"] as? Number)?.toFloat(),
                y2 = (args["y2"] as? Number)?.toFloat(),
            )
            "handoff" -> handoff(reason = (args["reason"] as? String) ?: "사용자 확인이 필요합니다.")
            else -> PhoneToolResult(
                ok = false,
                text = "알 수 없는 도구입니다: $name",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }
    }

    fun listApps(query: String?): PhoneToolResult {
        val pm = appContext.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = pm.queryIntentActivities(intent, 0)
        val q = query?.trim()?.lowercase().orEmpty()
        val lines = resolved.mapNotNull { ri ->
            val pkg = ri.activityInfo?.packageName ?: return@mapNotNull null
            if (safetyGate.isOwnPackage(pkg)) return@mapNotNull null
            val label = ri.loadLabel(pm)?.toString()?.trim().orEmpty().ifBlank { pkg }
            if (q.isNotEmpty() && !label.lowercase().contains(q) && !pkg.lowercase().contains(q)) {
                return@mapNotNull null
            }
            val blockedTag = if (safetyGate.isDeniedFinanceOrVaultPackage(pkg) || safetyGate.isProtectedSystemPackage(pkg)) {
                " [차단됨]"
            } else {
                ""
            }
            "$label · $pkg$blockedTag"
        }.distinct().sorted().take(80)

        val body = if (lines.isEmpty()) {
            "조건에 맞는 설치된 앱을 찾지 못했습니다."
        } else {
            "설치된 실행 가능 앱 (${lines.size}개):\n" + lines.joinToString("\n")
        }
        return PhoneToolResult(ok = true, text = body)
    }

    fun openApp(app: String?, url: String?, background: Boolean = true): PhoneToolResult {
        if (!url.isNullOrBlank() && !background) {
            return try {
                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                appContext.startActivity(intent)
                PhoneToolResult(ok = true, text = "메인 화면에서 URL을 열었습니다: $url")
            } catch (t: Throwable) {
                PhoneToolResult(ok = false, text = "URL 열기 실패: ${t.message}", errorCode = Proto.ERROR.NOT_LAUNCHABLE)
            }
        }

        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val pkg = resolvePackageName(app)
            ?: return PhoneToolResult(
                ok = false,
                text = "앱을 찾지 못했습니다('${app.orEmpty()}'). 먼저 apps()로 정확한 패키지명을 확인하세요.",
                errorCode = Proto.ERROR.NOT_LAUNCHABLE,
            )

        val verdict = safetyGate.enforce(
            verdict = safetyGate.checkPackageAccess(pkg, forOpen = true),
            action = "open",
            packageName = pkg,
        )
        if (!verdict.allowed) {
            return PhoneToolResult(
                ok = false,
                text = verdict.reason,
                packageName = pkg,
                errorCode = Proto.ERROR.SECURE_WINDOW,
                handoffRequired = true,
            )
        }

        val launchRes = try {
            control.send(Proto.OP.LAUNCH, owner) {
                putString(Proto.KEY.PACKAGE, pkg)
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

        SystemClock.sleep(550L)
        return readScreen(includeImage = false)
    }

    fun readScreen(includeImage: Boolean = false): PhoneToolResult {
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

        @Suppress("DEPRECATION")
        val rawBundles = res.getParcelableArrayList<Bundle>(Proto.KEY.ELEMENTS) ?: arrayListOf()
        val nodes = rawBundles.map { RawUiNode.fromBundle(it) }
        val portrait = res.getBoolean(Proto.KEY.PORTRAIT, true)
        val keyboardVisible = res.getBoolean(Proto.KEY.KEYBOARD_VISIBLE, false)
        val screenId = "b${screenSeq.incrementAndGet()}"
        val appLabel = resolveAppLabel(fgPkg)

        val formatted: FormattedScreen
        var obsToken: String? = null
        var imgB64: String? = null
        synchronized(lock) {
            formatted = ScreenFormat.format(
                screenId = screenId,
                packageName = fgPkg,
                appLabel = appLabel,
                nodes = nodes,
                safetyGate = safetyGate,
                previousDiffKeys = previousDiffKeys,
                portrait = portrait,
                keyboardVisible = keyboardVisible,
            )
            previousDiffKeys = formatted.elements.map { it.fingerprint.diffKey() }.toSet()
            latestScreen = formatted

            val jpeg = if (includeImage) res.getByteArray(Proto.KEY.JPEG) else null
            if (jpeg != null && jpeg.isNotEmpty()) {
                imgB64 = Base64.encodeToString(jpeg, Base64.NO_WRAP)
                obsToken = "obs_${UUID.randomUUID().toString().take(10)}"
                latestObservation = Observation(
                    token = obsToken!!,
                    screenId = screenId,
                    packageName = fgPkg,
                    expiresAtMs = System.currentTimeMillis() + BackgroundPolicy.OBSERVATION_DEFAULT_TTL_MS,
                )
            }
        }

        return PhoneToolResult(
            ok = true,
            text = formatted.text,
            screenId = formatted.screenId,
            packageName = fgPkg,
            observationToken = obsToken,
            imageBase64 = imgB64,
            imageMimeType = if (imgB64 != null) "image/jpeg" else null,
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

        // Pre-action fingerprint re-verification before injecting touch.
        val verifyErr = verifyFingerprintStillPresent(snapshot.packageName, target)
        if (verifyErr != null) return verifyErr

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

        val tapRes = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.TAP, owner) {
                putFloat(Proto.KEY.X, target.fingerprint.centerX())
                putFloat(Proto.KEY.Y, target.fingerprint.centerY())
                putBoolean(Proto.KEY.LONG, longPress)
                putLong(Proto.KEY.DEADLINE_MS, System.currentTimeMillis() + 5_000L)
            }
        } catch (fault: PrivilegedFault) {
            // Hard rule #6: NEVER auto-retry uncertain input.
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!tapRes.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(tapRes)
        }

        SystemClock.sleep(320L)
        return readScreen(includeImage = false)
    }

    fun typeText(screen: String?, id: Int?, text: String, submit: Boolean = false): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val snapshot = requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        val target = if (id != null) {
            snapshot.elements.firstOrNull { it.id == id }
                ?: return PhoneToolResult(
                    ok = false,
                    text = "화면 ${snapshot.screenId}에서 입력창 [$id]을 찾지 못했습니다.",
                    screenId = snapshot.screenId,
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
        } else {
            snapshot.elements.firstOrNull { it.node.editable && it.node.focused }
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

        if (target != null && !target.node.focused) {
            val verifyErr = verifyFingerprintStillPresent(snapshot.packageName, target)
            if (verifyErr != null) return verifyErr
            try {
                safetyGate.setInjectionInProgress(true)
                control.send(Proto.OP.TAP, owner) {
                    putFloat(Proto.KEY.X, target.fingerprint.centerX())
                    putFloat(Proto.KEY.Y, target.fingerprint.centerY())
                    putBoolean(Proto.KEY.LONG, false)
                    putLong(Proto.KEY.DEADLINE_MS, System.currentTimeMillis() + 5_000L)
                }
            } catch (fault: PrivilegedFault) {
                return faultResult(fault)
            } finally {
                safetyGate.setInjectionInProgress(false)
            }
            SystemClock.sleep(160L)
        }

        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.TEXT, owner) {
                putString(Proto.KEY.TEXT, text)
                putBoolean(Proto.KEY.SUBMIT, submit)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        SystemClock.sleep(280L)
        return readScreen(includeImage = false)
    }

    fun scroll(screen: String?, id: Int?, direction: String): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val snapshot = requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        val pkgVerdict = safetyGate.checkPackageAccess(snapshot.packageName, forOpen = false)
        if (pkgVerdict.blocked) {
            return PhoneToolResult(ok = false, text = pkgVerdict.reason, handoffRequired = true)
        }

        val container = if (id != null) snapshot.elements.firstOrNull { it.id == id }?.node else null
        val left = container?.left?.toFloat() ?: 0f
        val top = container?.top?.toFloat() ?: 0f
        val right = container?.right?.toFloat() ?: viewportWidth.toFloat()
        val bottom = container?.bottom?.toFloat() ?: viewportHeight.toFloat()
        val cx = (left + right) / 2f
        val cy = (top + bottom) / 2f
        val dx = (right - left) * 0.35f
        val dy = (bottom - top) * 0.35f

        val (x1, y1, x2, y2) = when (direction.lowercase()) {
            "up" -> listOf(cx, cy - dy, cx, cy + dy)
            "down" -> listOf(cx, cy + dy, cx, cy - dy)
            "left" -> listOf(cx - dx, cy, cx + dx, cy)
            "right" -> listOf(cx + dx, cy, cx - dx, cy)
            else -> return PhoneToolResult(
                ok = false,
                text = "지원하지 않는 스크롤 방향입니다: $direction",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }

        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.SCROLL, owner) {
                putFloat(Proto.KEY.X1, x1)
                putFloat(Proto.KEY.Y1, y1)
                putFloat(Proto.KEY.X2, x2)
                putFloat(Proto.KEY.Y2, y2)
                putLong(Proto.KEY.DURATION_MS, 350L)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        SystemClock.sleep(320L)
        return readScreen(includeImage = false)
    }

    fun pressKey(screen: String?, keyName: String): PhoneToolResult {
        val readyErr = checkReadyForBackground()
        if (readyErr != null) return readyErr

        val snapshot = requireCurrentSnapshot(screen) ?: return staleScreenResult(screen)
        val keyCode = when (keyName.lowercase()) {
            "back" -> KeyEvent.KEYCODE_BACK
            "home" -> KeyEvent.KEYCODE_HOME
            "recents" -> KeyEvent.KEYCODE_APP_SWITCH
            else -> return PhoneToolResult(
                ok = false,
                text = "지원하지 않는 키입니다: $keyName (back / home / recents)",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }

        val res = try {
            safetyGate.setInjectionInProgress(true)
            control.send(Proto.OP.KEY, owner) {
                putInt(Proto.KEY.KEY_CODE, keyCode)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        } finally {
            safetyGate.setInjectionInProgress(false)
        }
        if (!res.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(res)
        }

        SystemClock.sleep(300L)
        return readScreen(includeImage = false)
    }

    fun tapXy(
        observation: String?,
        x: Float?,
        y: Float?,
        action: String = "tap",
        x2: Float? = null,
        y2: Float? = null,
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
            if (cur == null || cur.token != observation || cur.used || System.currentTimeMillis() > cur.expiresAtMs) {
                return PhoneToolResult(
                    ok = false,
                    text = "observation 토큰이 만료되었거나 이미 사용되었습니다. screen(image=true)로 새로 캡처하세요.",
                    errorCode = Proto.ERROR.INVALID_ARGUMENT,
                )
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
            when (action.lowercase()) {
                "swipe" -> {
                    val tx2 = x2 ?: return PhoneToolResult(ok = false, text = "swipe에는 x2/y2가 필요합니다.")
                    val ty2 = y2 ?: return PhoneToolResult(ok = false, text = "swipe에는 x2/y2가 필요합니다.")
                    control.send(Proto.OP.SCROLL, owner) {
                        putFloat(Proto.KEY.X1, x)
                        putFloat(Proto.KEY.Y1, y)
                        putFloat(Proto.KEY.X2, tx2)
                        putFloat(Proto.KEY.Y2, ty2)
                        putLong(Proto.KEY.DURATION_MS, 350L)
                    }
                }
                "long" -> control.send(Proto.OP.TAP, owner) {
                    putFloat(Proto.KEY.X, x)
                    putFloat(Proto.KEY.Y, y)
                    putBoolean(Proto.KEY.LONG, true)
                    putLong(Proto.KEY.DEADLINE_MS, System.currentTimeMillis() + 5_000L)
                }
                else -> control.send(Proto.OP.TAP, owner) {
                    putFloat(Proto.KEY.X, x)
                    putFloat(Proto.KEY.Y, y)
                    putBoolean(Proto.KEY.LONG, false)
                    putLong(Proto.KEY.DEADLINE_MS, System.currentTimeMillis() + 5_000L)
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

        SystemClock.sleep(320L)
        return readScreen(includeImage = false)
    }

    /**
     * Local batch executor running up to [BackgroundPolicy.MAX_RUN_STEPS] (30) predictable steps
     * with `expect` checks (`exists` / `gone` / `changed`) to minimize LLM round trips.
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

        var currentScreenId = screen
        var lastResult: PhoneToolResult? = null
        for ((idx, item) in rawSteps.withIndex()) {
            val step = (item as? Map<*, *>)?.entries?.associate { it.key.toString() to it.value }
                ?: return PhoneToolResult(ok = false, text = "스텝 #${idx + 1} 형식이 잘못되었습니다.")
            val prevText = latestScreen?.text.orEmpty()
            val op = (step["op"] as? String)?.lowercase().orEmpty()
            val res = when (op) {
                "tap" -> tap(
                    screen = currentScreenId,
                    id = (step["id"] as? Number)?.toInt(),
                    text = step["text"] as? String,
                    longPress = (step["long"] as? Boolean) ?: false,
                )
                "type" -> typeText(
                    screen = currentScreenId,
                    id = (step["id"] as? Number)?.toInt(),
                    text = (step["text"] as? String) ?: "",
                    submit = (step["submit"] as? Boolean) ?: false,
                )
                "scroll" -> scroll(
                    screen = currentScreenId,
                    id = (step["id"] as? Number)?.toInt(),
                    direction = (step["direction"] as? String) ?: "down",
                )
                "key" -> pressKey(
                    screen = currentScreenId,
                    keyName = (step["key"] as? String) ?: "back",
                )
                "wait" -> {
                    val ms = ((step["ms"] as? Number)?.toLong() ?: 400L).coerceIn(50L, 5_000L)
                    SystemClock.sleep(ms)
                    readScreen(includeImage = false)
                }
                else -> PhoneToolResult(ok = false, text = "스텝 #${idx + 1}: 지원하지 않는 op=$op")
            }

            if (!res.ok) {
                return res.copy(text = "배치 실행 스텝 #${idx + 1}에서 중단됨:\n${res.text}")
            }
            currentScreenId = res.screenId ?: currentScreenId
            lastResult = res

            val expect = step["expect"] as? Map<*, *>
            if (expect != null) {
                val expectErr = evaluateExpect(expect, prevText, res.text)
                if (expectErr != null) {
                    return res.copy(
                        ok = false,
                        text = "배치 실행 스텝 #${idx + 1} expect 불일치($expectErr):\n${res.text}",
                    )
                }
            }
        }
        return lastResult ?: readScreen(includeImage = false)
    }

    fun handoff(reason: String): PhoneToolResult {
        var moved = false
        try {
            if (control.status().ready && control.activeOwnerCount() > 0) {
                val res = control.send(Proto.OP.HANDOFF_TO_MAIN, owner)
                moved = res.getBoolean("moved", false)
                control.releaseOwner(owner)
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

    fun release(): Boolean {
        synchronized(lock) {
            latestScreen = null
            previousDiffKeys = emptySet()
            latestObservation = null
        }
        safetyGate.resetTurn()
        return control.releaseOwner(owner)
    }

    private fun evaluateExpect(expect: Map<*, *>, prevText: String, nextText: String): String? {
        val exists = expect["exists"] as? String
        if (!exists.isNullOrBlank() && !nextText.contains(exists, ignoreCase = true)) {
            return "exists='$exists' 미발견"
        }
        val gone = expect["gone"] as? String
        if (!gone.isNullOrBlank() && nextText.contains(gone, ignoreCase = true)) {
            return "gone='$gone' 여전히 존재"
        }
        val changed = expect["changed"] as? Boolean
        if (changed == true && prevText == nextText) {
            return "화면 변화 없음"
        }
        return null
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

    /**
     * Re-reads the live UI tree immediately prior to injection and verifies the target element's
     * fingerprint (window, bounds, role, text/viewId) has not shifted out from under the cursor.
     */
    private fun verifyFingerprintStillPresent(pkg: String, target: FormattedElement): PhoneToolResult? {
        val fresh = try {
            control.send(Proto.OP.READ, owner) {
                putBoolean(Proto.KEY.INCLUDE_IMAGE, false)
            }
        } catch (fault: PrivilegedFault) {
            return faultResult(fault)
        }
        if (!fresh.getBoolean(Proto.KEY.OK, false)) {
            return bundleErrorResult(fresh)
        }
        @Suppress("DEPRECATION")
        val rawBundles = fresh.getParcelableArrayList<Bundle>(Proto.KEY.ELEMENTS) ?: arrayListOf()
        val nodes = rawBundles.map { RawUiNode.fromBundle(it) }
        val formatted = ScreenFormat.format(
            screenId = "verify",
            packageName = fresh.getString(Proto.KEY.FOREGROUND_PACKAGE) ?: pkg,
            appLabel = resolveAppLabel(pkg),
            nodes = nodes,
            safetyGate = safetyGate,
        )
        val stillMatches = formatted.elements.any { it.fingerprint.matches(target.fingerprint) }
        if (!stillMatches) {
            return PhoneToolResult(
                ok = false,
                text = "화면이 변경되어 요소 [${target.id}] '${target.label}'의 위치/상태가 달라졌습니다. screen()으로 다시 확인하세요.",
                errorCode = Proto.ERROR.INVALID_ARGUMENT,
            )
        }
        return null
    }

    private fun resolvePackageName(app: String?): String? {
        val raw = app?.trim().orEmpty()
        if (raw.isEmpty()) return null
        val pm = appContext.packageManager
        if (pm.getLaunchIntentForPackage(raw) != null) return raw
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = pm.queryIntentActivities(intent, 0)
        val exact = resolved.firstOrNull {
            it.loadLabel(pm)?.toString()?.trim().equals(raw, ignoreCase = true)
        }
        if (exact != null) return exact.activityInfo.packageName
        val partial = resolved.firstOrNull {
            val lbl = it.loadLabel(pm)?.toString()?.trim().orEmpty()
            lbl.contains(raw, ignoreCase = true) || it.activityInfo.packageName.contains(raw, ignoreCase = true)
        }
        return partial?.activityInfo?.packageName
    }

    private fun resolveAppLabel(pkg: String): String {
        if (pkg.isBlank()) return ""
        return try {
            val ai = appContext.packageManager.getApplicationInfo(pkg, 0)
            appContext.packageManager.getApplicationLabel(ai)?.toString().orEmpty()
        } catch (_: Throwable) {
            pkg
        }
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
}
