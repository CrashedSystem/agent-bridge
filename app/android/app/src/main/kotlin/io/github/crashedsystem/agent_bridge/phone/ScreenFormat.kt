package io.github.crashedsystem.agent_bridge.phone

import io.github.crashedsystem.agent_bridge.phone.background.RawUiNode

/**
 * Stable fingerprint used to verify an indexed element `[id]` still matches the intended UI node
 * before injecting a tap or text input.
 */
data class ElementFingerprint(
    val windowId: Int,
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val role: String,
    val label: String,
    val viewId: String,
) {
    fun centerX(): Float = (left + right) / 2f
    fun centerY(): Float = (top + bottom) / 2f

    fun matches(other: ElementFingerprint): Boolean {
        if (windowId != other.windowId) return false
        if (role != other.role) return false
        if (viewId.isNotEmpty() && other.viewId.isNotEmpty() && viewId != other.viewId) return false
        if (label.isNotEmpty() && other.label.isNotEmpty() && label != other.label) return false
        val dx = kotlin.math.abs(centerX() - other.centerX())
        val dy = kotlin.math.abs(centerY() - other.centerY())
        return dx <= 48f && dy <= 48f
    }

    fun diffKey(): String = "$role|$viewId|$label"
}

data class FormattedElement(
    val id: Int,
    val role: String,
    val label: String,
    val node: RawUiNode,
    val fingerprint: ElementFingerprint,
    val isNew: Boolean,
    val isSensitive: Boolean,
)

data class FormattedScreen(
    val screenId: String,
    val packageName: String,
    val text: String,
    val elements: List<FormattedElement>,
    val poorTree: Boolean,
    val truncated: Boolean,
)

/**
 * Compresses raw accessibility nodes into a compact ~3,000-character indexed text representation:
 * - Folds pure layout containers and merges child labels into clickable rows (max 60 chars/label).
 * - Assigns `[1]`, `[2]` indices scoped to snapshot `b<n>`.
 * - Marks newly appeared elements with `+` and sensitive elements with `⚠`.
 * - Masks passwords, credit card numbers (13–19 digits), Korean RRNs, and OTP/auth codes (`••••`).
 * - Emits a `[POOR_TREE]` vision/handoff hint when readable text nodes are fewer than 5.
 */
object ScreenFormat {
    const val MAX_CHARS: Int = 3_000
    const val MAX_LABEL_CHARS: Int = 60
    const val POOR_TREE_TEXT_THRESHOLD: Int = 5
    const val MASK: String = "••••"

    private val CARD_NUMBER_RE = Regex("""(?<!\d)(?:\d[ -]?){13,19}(?!\d)""")
    private val KOREAN_RRN_RE = Regex("""(?<!\d)\d{6}-?[1-4]\d{6}(?!\d)""")
    private val OTP_CONTEXT_RE = Regex(
        """(?i)(인증번호|인증코드|보안코드|otp|verification\s*code|auth\s*code|passcode|pin)\s*[:：\-]?\s*(\d{4,8})""",
    )

    fun maskSensitiveText(raw: String, isPassword: Boolean = false): String {
        if (isPassword) return if (raw.isEmpty()) "" else MASK
        if (raw.isEmpty()) return ""
        var out = KOREAN_RRN_RE.replace(raw, MASK)
        out = CARD_NUMBER_RE.replace(out) { m ->
            val digits = m.value.count { it.isDigit() }
            if (digits in 13..19) MASK else m.value
        }
        out = OTP_CONTEXT_RE.replace(out) { m -> "${m.groupValues[1]} $MASK" }
        return out
    }

    fun format(
        screenId: String,
        packageName: String,
        appLabel: String,
        nodes: List<RawUiNode>,
        safetyGate: SafetyGate,
        previousDiffKeys: Set<String> = emptySet(),
        portrait: Boolean = true,
        keyboardVisible: Boolean = false,
        maxChars: Int = MAX_CHARS,
    ): FormattedScreen {
        val visibleNodes = nodes.filter { it.visibleToUser && (it.right - it.left) > 0 && (it.bottom - it.top) > 0 }
        val merged = foldInteractiveRows(visibleNodes)

        val readableTextCount = visibleNodes.count { n ->
            val t = n.text.trim().ifEmpty { n.contentDescription.trim() }
            t.isNotEmpty()
        }
        val poorTree = readableTextCount < POOR_TREE_TEXT_THRESHOLD

        val elements = ArrayList<FormattedElement>(merged.size)
        var nextId = 1
        for (candidate in merged) {
            val node = candidate.node
            val role = roleOf(node)
            val isSecret = safetyGate.isSecretField(node)
            val rawLabel = candidate.mergedLabel.ifBlank {
                node.text.ifBlank { node.contentDescription.ifBlank { node.hintText } }
            }
            val maskedLabel = clipLabel(maskSensitiveText(rawLabel.replace('\n', ' ').trim(), isPassword = isSecret))
            val fp = ElementFingerprint(
                windowId = node.windowId,
                left = node.left,
                top = node.top,
                right = node.right,
                bottom = node.bottom,
                role = role,
                label = maskedLabel,
                viewId = node.viewId,
            )
            val isNew = previousDiffKeys.isNotEmpty() && !previousDiffKeys.contains(fp.diffKey())
            val isSensitive = safetyGate.isSensitiveNode(node)
            elements.add(
                FormattedElement(
                    id = nextId++,
                    role = role,
                    label = maskedLabel,
                    node = node,
                    fingerprint = fp,
                    isNew = isNew,
                    isSensitive = isSensitive,
                ),
            )
        }

        val orientText = if (portrait) "세로" else "가로"
        val imeText = if (keyboardVisible) "키보드 표시" else "키보드 숨김"
        val displayApp = appLabel.ifBlank { packageName.ifBlank { "알 수 없음" } }

        val sb = StringBuilder(minOf(maxChars, 2048))
        sb.append("화면 ").append(screenId)
            .append(" · ").append(displayApp)
            .append(" · ").append(orientText)
            .append(" · ").append(imeText)
            .append(" · 총 ").append(elements.size).append("개 항목\n")

        val maxY = visibleNodes.maxOfOrNull { it.bottom }?.coerceAtLeast(1) ?: 1600
        val topBoundary = (maxY * 0.16f).toInt()
        val bottomBoundary = (maxY * 0.84f).toInt()

        val topGroup = elements.filter { it.node.bottom <= topBoundary }
        val bottomGroup = elements.filter { it.node.top >= bottomBoundary && it !in topGroup }
        val middleGroup = elements.filter { it !in topGroup && it !in bottomGroup }

        val poorHint = if (poorTree) {
            "\n[POOR_TREE] 텍스트 요소가 적습니다(${readableTextCount}개). 비전 모델이면 screen(image=true)로 확인하고, 불가하면 즉시 handoff 하세요."
        } else {
            ""
        }
        val truncMarker = "\n…(3,000자 예산으로 생략됨)"
        val reserve = poorHint.length + truncMarker.length
        var truncated = false

        fun appendSection(title: String, list: List<FormattedElement>) {
            if (list.isEmpty() || truncated) return
            val header = "$title\n"
            if (sb.length + header.length + reserve > maxChars) {
                truncated = true
                return
            }
            sb.append(header)
            for (el in list) {
                val line = renderElementLine(el)
                if (sb.length + line.length + reserve > maxChars) {
                    truncated = true
                    return
                }
                sb.append(line)
            }
        }

        appendSection("상단", topGroup)
        appendSection("본문", middleGroup)
        appendSection("하단", bottomGroup)

        if (truncated) {
            sb.append(truncMarker)
        }
        if (poorTree) {
            sb.append(poorHint)
        }

        val finalText = if (sb.length > maxChars) sb.substring(0, maxChars) else sb.toString()
        return FormattedScreen(
            screenId = screenId,
            packageName = packageName,
            text = finalText.trimEnd(),
            elements = elements,
            poorTree = poorTree,
            truncated = truncated,
        )
    }

    private fun renderElementLine(el: FormattedElement): String {
        val n = el.node
        val prefix = buildString {
            append(' ')
            if (el.isSensitive) append('⚠')
            if (el.isNew) append('+')
            append('[').append(el.id).append("] ")
        }
        val details = buildList {
            if (n.editable) {
                val hint = clipLabel(maskSensitiveText(n.hintText.trim(), isPassword = n.password))
                val value = clipLabel(maskSensitiveText(n.text.trim(), isPassword = n.password))
                val desc = buildString {
                    if (hint.isNotEmpty()) append('"').append(hint).append('"')
                    if (value.isNotEmpty()) {
                        if (isNotEmpty()) append(" = ")
                        append('"').append(value).append('"')
                    }
                }
                add(if (desc.isNotEmpty()) "${el.role} $desc" else el.role)
            } else {
                add(if (el.label.isNotEmpty()) "${el.role} ${el.label}" else el.role)
            }
            if (n.focused) add("포커스됨")
            if (n.checkable) add(if (n.checked) "선택됨" else "미선택")
            if (n.scrollable) add("스크롤 가능")
            if (!n.enabled) add("비활성")
        }
        return "$prefix${details.joinToString(" · ")}\n"
    }

    private data class Candidate(val node: RawUiNode, val mergedLabel: String)

    /**
     * Collapses layout-only wrappers and merges non-interactive descendant text inside clickable rows.
     */
    private fun foldInteractiveRows(nodes: List<RawUiNode>): List<Candidate> {
        val out = ArrayList<Candidate>(nodes.size)
        var i = 0
        while (i < nodes.size) {
            val cur = nodes[i]
            val interactive = cur.clickable || cur.longClickable || cur.editable || cur.scrollable || cur.checkable
            if (interactive) {
                val parts = LinkedHashSet<String>()
                fun addPiece(s: String) {
                    val t = s.trim()
                    if (t.isNotEmpty()) parts.add(t)
                }
                addPiece(cur.text)
                addPiece(cur.contentDescription)
                if (cur.editable) addPiece(cur.hintText)

                // Absorb purely descriptive child text nodes directly nested inside this clickable row
                // (do not swallow nested interactive children like separate buttons inside a list item).
                var j = i + 1
                while (j < nodes.size && nodes[j].depth > cur.depth) {
                    val child = nodes[j]
                    val childInteractive =
                        child.clickable || child.longClickable || child.editable || child.scrollable || child.checkable
                    if (childInteractive) break
                    addPiece(child.text)
                    addPiece(child.contentDescription)
                    j++
                }
                val mergedLabel = parts.joinToString(" · ")
                out.add(Candidate(cur, mergedLabel))
                i = j
            } else {
                val ownText = cur.text.trim().ifEmpty { cur.contentDescription.trim() }
                if (ownText.isNotEmpty()) {
                    out.add(Candidate(cur, ownText))
                }
                i++
            }
        }
        return out
    }

    private fun roleOf(node: RawUiNode): String = when {
        node.editable -> "입력창"
        node.checkable -> "체크박스"
        node.scrollable && !node.clickable -> "목록"
        node.className.contains("Button", ignoreCase = true) || node.clickable -> "버튼"
        else -> "텍스트"
    }

    private fun clipLabel(text: String): String =
        if (text.length <= MAX_LABEL_CHARS) text else text.substring(0, MAX_LABEL_CHARS - 1) + "…"
}
