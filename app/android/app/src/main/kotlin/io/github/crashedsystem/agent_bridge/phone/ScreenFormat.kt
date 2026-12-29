package io.github.crashedsystem.agent_bridge.phone

import io.github.crashedsystem.agent_bridge.phone.background.RawUiNode
import io.github.crashedsystem.agent_bridge.phone.background.ScrollFlags
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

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
        val dx = abs(centerX() - other.centerX())
        val dy = abs(centerY() - other.centerY())
        return dx <= 56f && dy <= 56f
    }

    fun diffKey(): String = "$role|$label"
}

data class FormattedElement(
    val id: Int,
    val role: String,
    val label: String,
    val node: RawUiNode,
    val fingerprint: ElementFingerprint,
    val isNew: Boolean,
    val isSensitive: Boolean,
    val isList: Boolean = false,
    val indentLevel: Int = 1,
    val scrollSummary: String = "",
    val stateSummary: String = "",
)

data class FormattedScreen(
    val screenId: String,
    val packageName: String,
    val text: String,
    val elements: List<FormattedElement>,
    val poorTree: Boolean,
    val truncated: Boolean,
    val containsMaskedFinancialId: Boolean = false,
)

/**
 * List item deduplicator ported from `dsh-Go`'s `UiTree.CollectedItems`.
 * Handles edge-clipped rows becoming fully visible on subsequent scroll pages.
 */
class CollectedItems(private val maxChars: Int = 16_000) {
    private val items = ArrayList<String>()
    private var totalChars = 0

    fun add(raw: String): Boolean {
        val text = raw.trim()
        if (text.isEmpty()) return false
        for (i in items.indices) {
            val existing = items[i]
            if (existing == text) return false
            if (text.length >= 4 && existing.contains(text)) return false
            if (existing.length >= 4 && text.contains(existing)) {
                val delta = text.length - existing.length
                if (totalChars + delta <= maxChars) {
                    items[i] = text
                    totalChars += delta
                    return true
                }
                return false
            }
        }
        if (totalChars + text.length + 2 > maxChars) return false
        items.add(text)
        totalChars += text.length + 2
        return true
    }

    fun size(): Int = items.size
    fun isFull(): Boolean = totalChars >= maxChars - 32
    fun entries(): List<String> = items.toList()
}

/**
 * High-density screen compressor ported directly from `ccch1mneyyy/dsh-Go`'s `ScreenFormat.kt`
 * and `ScreenMask.kt`:
 * - Rich role taxonomy (`입력창`, `목록`, `스위치`, `체크박스`, `라디오`, `슬라이더`, `드롭다운`, `링크`, `탭`, `버튼`, `제목`, `텍스트`).
 * - Scroll direction summary (`위아래/아래로/위로/좌우/오른쪽/왼쪽 스크롤 가능`).
 * - Clickable row text folding + single non-clickable checkbox absorption (Settings rows).
 * - Multi-window (`팝업`) + zone splitting (`상단`/`본문`/`하단`) with bottom-zone budget reservation.
 * - Horizontal row merging (short same-row buttons/tabs joined with `"   "`, max 64 chars/line).
 * - `NEW_RATIO_LIMIT = 0.6` suppressing noisy `+` markers on full page navigations.
 * - `detail = true` appending `@centerX,centerY` (and `viewId` tail) for precise debugging/targeting.
 * - Luhn bank card masking (excluding order/tracking numbers) + Korean RRN + PRC ID + OTP masking.
 */
object ScreenFormat {
    const val MAX_CHARS: Int = 3_000
    const val MAX_LABEL_CHARS: Int = 60
    const val POOR_TREE_TEXT_THRESHOLD: Int = 5
    const val NEW_RATIO_LIMIT: Double = 0.6
    const val MERGE_LABEL_MAX: Int = 16
    const val ROW_CHAR_CAP: Int = 64
    const val MASK: String = "••••"

    private val INVISIBLE_RE = Regex("""[\u200B-\u200F\u2060\uFEFF]""")
    private val MULTI_WS_RE = Regex("""\s+""")
    private val CARD_CANDIDATE_RE = Regex("""(?<!\d)(?:\d[ -]?){13,19}(?!\d)""")
    private val KOREAN_RRN_RE = Regex("""(?<!\d)\d{6}-?[1-4]\d{6}(?!\d)""")
    private val PRC_ID_RE = Regex("""(?<!\d)\d{17}[\dXx](?!\d)""")
    private val OTP_CONTEXT_RE = Regex(
        """(?i)(인증번호|인증코드|보안코드|otp|verification\s*code|auth\s*code|passcode|pin)\s*[:：\-]?\s*(\d{4,8})""",
    )
    private val NOT_CARD_CONTEXT = listOf(
        "주문", "운송장", "송장", "배송", "택배", "물류", "거래번호", "승인번호", "바코드", "일련번호",
        "订单", "单号", "运单", "物流", "快递", "编号", "流水", "交易号", "条码", "序列号",
        "order", "tracking", "no.", "id:", "ref",
    )

    fun cleanText(raw: String): String {
        if (raw.isEmpty()) return ""
        val stripped = INVISIBLE_RE.replace(raw, "")
        return MULTI_WS_RE.replace(stripped, " ").trim()
    }

    private fun passesLuhn(digits: String): Boolean {
        var sum = 0
        var dbl = false
        for (i in digits.length - 1 downTo 0) {
            var d = digits[i] - '0'
            if (dbl) {
                d *= 2
                if (d > 9) d -= 9
            }
            sum += d
            dbl = !dbl
        }
        return sum % 10 == 0
    }

    private fun passesPrcIdChecksum(id: String): Boolean {
        if (id.length != 18) return false
        val weights = intArrayOf(7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2)
        val table = "10X98765432"
        var sum = 0
        for (i in 0 until 17) {
            val d = id[i] - '0'
            if (d !in 0..9) return false
            sum += d * weights[i]
        }
        return table[sum % 11] == id[17].uppercaseChar()
    }

    fun maskSensitiveText(raw: String, isPassword: Boolean = false): String {
        if (isPassword) return if (raw.isEmpty()) "" else MASK
        val cleaned = cleanText(raw)
        if (cleaned.isEmpty()) return ""
        var out = KOREAN_RRN_RE.replace(cleaned, MASK)
        out = PRC_ID_RE.replace(out) { m ->
            if (passesPrcIdChecksum(m.value)) MASK else m.value
        }
        out = CARD_CANDIDATE_RE.replace(out) { m ->
            val digits = m.value.filter { it.isDigit() }
            if (digits.length !in 13..19) return@replace m.value
            val start = max(0, m.range.first - 12)
            val before = out.substring(start, m.range.first).lowercase()
            if (NOT_CARD_CONTEXT.any { before.contains(it) }) return@replace m.value
            // Mask 16-digit PANs and any Luhn-valid 13-19 digit card numbers.
            if (digits.length == 16 || passesLuhn(digits)) MASK else m.value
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
        detail: Boolean = false,
        maxChars: Int = MAX_CHARS,
    ): FormattedScreen {
        val visibleNodes = nodes.filter { it.visibleToUser && (it.right - it.left) > 0 && (it.bottom - it.top) > 0 }
        val folded = foldNodes(visibleNodes)

        val readableTextCount = visibleNodes.count { n ->
            val t = cleanText(n.text).ifEmpty { cleanText(n.contentDescription) }
            t.isNotEmpty()
        }
        val poorTree = readableTextCount < POOR_TREE_TEXT_THRESHOLD

        var containsFinancialMask = false
        val prelim = ArrayList<PrelimElement>(folded.size)
        for (cand in folded) {
            val node = cand.node
            val isList = cand.isList
            val isSecret = safetyGate.isSecretField(node)
            val role = if (isList) "목록" else roleOf(node, cand.absorbedCheckable, isSecret)
            val rawLabel = cand.mergedLabel.ifBlank {
                cleanText(node.text).ifBlank {
                    cleanText(node.contentDescription).ifBlank {
                        cleanText(node.hintText).ifBlank { idTail(node.viewId) }
                    }
                }
            }
            val masked = maskSensitiveText(rawLabel, isPassword = isSecret)
            if (masked != cleanText(rawLabel) && (KOREAN_RRN_RE.containsMatchIn(rawLabel) || CARD_CANDIDATE_RE.containsMatchIn(rawLabel))) {
                containsFinancialMask = true
            }
            val label = clipLabel(masked)
            val fp = ElementFingerprint(
                windowId = node.windowId,
                left = node.left,
                top = node.top,
                right = node.right,
                bottom = node.bottom,
                role = role,
                label = label,
                viewId = node.viewId,
            )
            val interactive = node.clickable || node.longClickable || node.checkable || cand.absorbedCheckable
            val isSensitive = !isList && interactive && role != "텍스트" && safetyGate.isSensitiveNode(node)
            val scrollSummary = if (isList || node.scrollable) describeScroll(node, cand.horizontalHint) else ""
            val stateSummary = describeState(node, role, cand.absorbedCheckable, cand.absorbedChecked)
            prelim.add(
                PrelimElement(
                    role = role,
                    label = label,
                    node = node,
                    fingerprint = fp,
                    isSensitive = isSensitive,
                    isList = isList,
                    indentLevel = cand.indentLevel,
                    scrollSummary = scrollSummary,
                    stateSummary = stateSummary,
                ),
            )
        }

        // Apply NEW_RATIO_LIMIT (dsh-Go): suppress noisy '+' markers on full page transitions.
        val nonListCount = prelim.count { !it.isList }
        val newCount = if (previousDiffKeys.isEmpty()) {
            0
        } else {
            prelim.count { !it.isList && !previousDiffKeys.contains(it.fingerprint.diffKey()) }
        }
        val showNewMarkers = previousDiffKeys.isNotEmpty() &&
            nonListCount > 0 &&
            (newCount.toDouble() / nonListCount.toDouble()) <= NEW_RATIO_LIMIT

        val elements = ArrayList<FormattedElement>(prelim.size)
        for ((idx, p) in prelim.withIndex()) {
            val isNew = showNewMarkers && !p.isList && !previousDiffKeys.contains(p.fingerprint.diffKey())
            elements.add(
                FormattedElement(
                    id = idx + 1,
                    role = p.role,
                    label = p.label,
                    node = p.node,
                    fingerprint = p.fingerprint,
                    isNew = isNew,
                    isSensitive = p.isSensitive,
                    isList = p.isList,
                    indentLevel = p.indentLevel,
                    scrollSummary = p.scrollSummary,
                    stateSummary = p.stateSummary,
                ),
            )
        }

        val orientText = if (portrait) "세로" else "가로"
        val imeText = if (keyboardVisible) "키보드 표시" else "키보드 숨김"
        val displayApp = appLabel.ifBlank { packageName.ifBlank { "알 수 없음" } }
        val header = "화면 $screenId · $displayApp · $orientText · $imeText · 총 ${elements.size}개 항목\n"

        // Multi-window detection: separate popup/dialog windows from the primary window.
        val distinctWindows = elements.map { it.node.windowId }.distinct()
        val mainWindowId = distinctWindows.lastOrNull()
        val popupElements = if (distinctWindows.size > 1) {
            elements.filter { it.node.windowId != mainWindowId }
        } else {
            emptyList()
        }
        val mainElements = if (distinctWindows.size > 1) {
            elements.filter { it.node.windowId == mainWindowId }
        } else {
            elements
        }

        val maxY = visibleNodes.maxOfOrNull { it.bottom }?.coerceAtLeast(1) ?: 1600
        val topBoundary = (maxY * 0.20f).toInt()
        val bottomBoundary = (maxY * 0.86f).toInt()

        val topGroup = mainElements.filter { !it.isList && it.node.centerY() < topBoundary }
        val bottomGroup = mainElements.filter { !it.isList && it.node.centerY() > bottomBoundary && it !in topGroup }
        val middleGroup = mainElements.filter { it !in topGroup && it !in bottomGroup }

        val poorHint = if (poorTree) {
            "\n[POOR_TREE] 텍스트 요소가 적습니다(${readableTextCount}개). 비전 모델이면 screen(image=true)로 확인하고, 불가하면 즉시 handoff 하세요."
        } else {
            ""
        }

        val popupLines = buildSectionLines(popupElements, detail)
        val topLines = buildSectionLines(topGroup, detail)
        val middleLines = buildSectionLines(middleGroup, detail)
        val bottomLines = buildSectionLines(bottomGroup, detail)

        val sb = StringBuilder(min(maxChars, 2048))
        sb.append(header)

        // Reserve space for bottom navigation zone when budget allows (dsh-Go pattern).
        val bottomBlock = if (bottomLines.isNotEmpty()) {
            "하단\n" + bottomLines.joinToString("")
        } else {
            ""
        }
        val reserveBottom = bottomBlock.isNotEmpty() && (header.length + bottomBlock.length + 120 < (maxChars * 2) / 3)
        val truncReserve = 42 + poorHint.length + (if (reserveBottom) bottomBlock.length else 0)

        var truncated = false
        var omittedItems = 0

        fun appendSection(title: String, lines: List<RenderedLine>) {
            if (lines.isEmpty()) return
            if (truncated) {
                omittedItems += lines.sumOf { it.elementCount }
                return
            }
            val titleLine = "$title\n"
            if (sb.length + titleLine.length + truncReserve > maxChars) {
                truncated = true
                omittedItems += lines.sumOf { it.elementCount }
                return
            }
            sb.append(titleLine)
            for (line in lines) {
                if (sb.length + line.text.length + truncReserve > maxChars) {
                    truncated = true
                    omittedItems += line.elementCount
                } else if (!truncated) {
                    sb.append(line.text)
                }
            }
        }

        if (popupLines.isNotEmpty()) {
            val popupTitle = popupElements.firstOrNull()?.node?.windowTitle?.take(20).orEmpty()
            appendSection(if (popupTitle.isNotBlank()) "팝업 · $popupTitle" else "팝업", popupLines)
        }
        appendSection("상단", topLines)
        appendSection("본문", middleLines)
        if (reserveBottom) {
            if (truncated && omittedItems > 0) {
                sb.append("…외 ${omittedItems}개 항목 (collect 또는 scroll 사용)\n")
            }
            sb.append(bottomBlock)
        } else {
            appendSection("하단", bottomLines)
            if (truncated && omittedItems > 0) {
                sb.append("…외 ${omittedItems}개 항목 (collect 또는 scroll 사용)\n")
            }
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
            containsMaskedFinancialId = containsFinancialMask,
        )
    }

    private data class RenderedLine(val text: String, val elementCount: Int)

    /**
     * Renders lines for a section, merging adjacent short leaf buttons/tabs on the same horizontal row
     * separated by 3 spaces (`"   "`), ported from `dsh-Go`'s `mergeable`.
     */
    private fun buildSectionLines(list: List<FormattedElement>, detail: Boolean): List<RenderedLine> {
        if (list.isEmpty()) return emptyList()
        val out = ArrayList<RenderedLine>(list.size)
        var i = 0
        while (i < list.size) {
            val first = list[i]
            val indentStr = if (first.isList && first.indentLevel <= 1) "" else " ".repeat(first.indentLevel.coerceIn(1, 3))
            val firstBody = renderElementBody(first, detail)
            val lineSb = StringBuilder(indentStr).append(firstBody)
            var count = 1

            if (isMergeCandidate(first, detail)) {
                var prev = first
                var j = i + 1
                while (j < list.size) {
                    val next = list[j]
                    if (!canMergeOnSameRow(prev, next, detail)) break
                    val nextBody = renderElementBody(next, detail)
                    if (lineSb.length + 3 + nextBody.length > ROW_CHAR_CAP) break
                    lineSb.append("   ").append(nextBody)
                    prev = next
                    count++
                    j++
                }
                i = j
            } else {
                i++
            }
            lineSb.append('\n')
            out.add(RenderedLine(lineSb.toString(), count))
        }
        return out
    }

    private fun isMergeCandidate(el: FormattedElement, detail: Boolean): Boolean =
        !detail && !el.isList && !el.node.editable && el.role.isNotEmpty() && el.label.length <= MERGE_LABEL_MAX

    private fun canMergeOnSameRow(a: FormattedElement, b: FormattedElement, detail: Boolean): Boolean {
        if (!isMergeCandidate(b, detail)) return false
        if (a.role != b.role || a.indentLevel != b.indentLevel) return false
        if (b.node.left < a.node.left) return false
        return rowOverlap(a.node, b.node) >= 0.5f
    }

    private fun rowOverlap(a: RawUiNode, b: RawUiNode): Float {
        val overlap = min(a.bottom, b.bottom) - max(a.top, b.top)
        if (overlap <= 0) return 0f
        val minH = min(a.bottom - a.top, b.bottom - b.top).coerceAtLeast(1)
        return overlap.toFloat() / minH.toFloat()
    }

    private fun renderElementBody(el: FormattedElement, detail: Boolean): String {
        val n = el.node
        val prefix = buildString {
            if (el.isSensitive) append('⚠')
            if (el.isNew) append('+')
            if (el.isList) {
                append("목록 [").append(el.id).append(']')
            } else {
                append('[').append(el.id).append(']')
            }
        }
        val parts = ArrayList<String>(4)
        if (el.isList) {
            if (el.label.isNotEmpty()) parts.add(el.label)
            if (el.scrollSummary.isNotEmpty()) parts.add(el.scrollSummary)
        } else if (n.editable) {
            val isSecret = n.password || el.role.contains("불가")
            val hint = clipLabel(maskSensitiveText(n.hintText, isPassword = isSecret))
            val value = if (n.showingHintText) "" else clipLabel(maskSensitiveText(n.text, isPassword = isSecret))
            val desc = buildString {
                if (hint.isNotEmpty()) append('"').append(hint).append('"')
                if (value.isNotEmpty()) {
                    if (isNotEmpty()) append(" = ")
                    append('"').append(value).append('"')
                }
            }
            parts.add(if (desc.isNotEmpty()) "${el.role} $desc" else el.role)
            if (n.showingHintText && value.isEmpty() && !isSecret) parts.add("비어있음")
            if (n.focused) parts.add("포커스됨")
            if (!n.enabled) parts.add("비활성")
        } else {
            val head = when {
                el.role.isNotEmpty() && el.label.isNotEmpty() -> "${el.role} ${el.label}"
                el.label.isNotEmpty() -> el.label
                el.role.isNotEmpty() -> el.role
                else -> "요소"
            }
            parts.add(head)
            if (el.stateSummary.isNotEmpty()) parts.add(el.stateSummary)
            if (el.scrollSummary.isNotEmpty()) parts.add(el.scrollSummary)
            if (!n.enabled) parts.add("비활성")
        }

        val body = buildString {
            append(prefix)
            if (parts.isNotEmpty()) {
                append(' ').append(parts.joinToString(" · "))
            }
            if (detail) {
                append(" @").append(el.fingerprint.centerX().toInt()).append(',').append(el.fingerprint.centerY().toInt())
                val tail = idTail(n.viewId)
                if (tail.isNotEmpty()) append(" #").append(tail)
            }
        }
        return body
    }

    private data class Candidate(
        val node: RawUiNode,
        val mergedLabel: String,
        val isList: Boolean = false,
        val indentLevel: Int = 1,
        val horizontalHint: Boolean = false,
        val absorbedCheckable: Boolean = false,
        val absorbedChecked: Boolean = false,
    )

    private data class PrelimElement(
        val role: String,
        val label: String,
        val node: RawUiNode,
        val fingerprint: ElementFingerprint,
        val isSensitive: Boolean,
        val isList: Boolean,
        val indentLevel: Int,
        val scrollSummary: String,
        val stateSummary: String,
    )

    /**
     * Tree folder ported from `dsh-Go`'s `ScreenFormat.flatten`:
     * - Emits scrollable containers as `LIST` nodes with children indented inside them.
     * - Collapses clickable rows by merging non-interactive descendant labels (`" · "`)
     *   and absorbing a single non-clickable checkbox/switch child (Android Settings rows).
     * - Preserves nested interactive controls (e.g. a button inside a clickable card) at deeper indent.
     */
    private fun foldNodes(nodes: List<RawUiNode>): List<Candidate> {
        val out = ArrayList<Candidate>(nodes.size)
        val listDepthStack = ArrayDeque<Int>()
        var i = 0
        while (i < nodes.size) {
            val cur = nodes[i]
            while (listDepthStack.isNotEmpty() && cur.depth <= listDepthStack.last()) {
                listDepthStack.removeLast()
            }
            val inList = listDepthStack.isNotEmpty()
            val baseIndent = if (inList) 2 else 1

            // 1. Editable input
            if (cur.editable) {
                out.add(Candidate(cur, "", isList = false, indentLevel = baseIndent))
                i++
                continue
            }

            // 2. Scrollable container (list) with children
            val hasChildren = (i + 1 < nodes.size && nodes[i + 1].depth > cur.depth)
            if (cur.scrollable && hasChildren && !cur.clickable) {
                val horizHint = detectHorizontalChildren(nodes, i)
                val label = cleanText(cur.contentDescription)
                out.add(
                    Candidate(
                        node = cur,
                        mergedLabel = label,
                        isList = true,
                        indentLevel = if (inList) 2 else 1,
                        horizontalHint = horizHint,
                    ),
                )
                listDepthStack.addLast(cur.depth)
                i++
                continue
            }

            // 3. Actionable node (clickable / longClickable / checkable)
            val actionable = cur.clickable || cur.longClickable || cur.checkable
            if (actionable) {
                val parts = LinkedHashSet<String>()
                fun addPiece(s: String) {
                    val t = cleanText(s)
                    if (t.isNotEmpty()) parts.add(t)
                }
                addPiece(cur.text)
                addPiece(cur.contentDescription)

                var absorbedCheckable = false
                var absorbedChecked = false
                var j = i + 1
                while (j < nodes.size && nodes[j].depth > cur.depth) {
                    val child = nodes[j]
                    val childActionable = child.clickable || child.longClickable || child.editable || child.scrollable
                    if (childActionable) break
                    if (child.checkable && !child.clickable && !cur.checkable) {
                        absorbedCheckable = true
                        absorbedChecked = child.checked
                    }
                    addPiece(child.text)
                    addPiece(child.contentDescription)
                    j++
                }

                // Wrapper folding: if this clickable wrapper has no readable text itself and immediately
                // contains nested interactive children, let the children stand on their own.
                val nextIsNestedInteractive = (j < nodes.size && nodes[j].depth > cur.depth)
                if (parts.isEmpty() && !absorbedCheckable && nextIsNestedInteractive && !cur.checkable) {
                    i++
                    continue
                }

                val mergedLabel = parts.joinToString(" · ")
                out.add(
                    Candidate(
                        node = cur,
                        mergedLabel = mergedLabel,
                        isList = false,
                        indentLevel = baseIndent,
                        absorbedCheckable = absorbedCheckable,
                        absorbedChecked = absorbedChecked,
                    ),
                )
                i = j
                continue
            }

            // 4. Non-interactive readable text node
            val ownText = cleanText(cur.text).ifEmpty { cleanText(cur.contentDescription) }
            if (ownText.isNotEmpty()) {
                out.add(Candidate(cur, ownText, isList = false, indentLevel = baseIndent))
            }
            i++
        }
        return out
    }

    private fun detectHorizontalChildren(nodes: List<RawUiNode>, parentIdx: Int): Boolean {
        val parent = nodes[parentIdx]
        val hasHorizFlag = (parent.scrollFlags and (ScrollFlags.LEFT or ScrollFlags.RIGHT)) != 0
        val hasVertFlag = (parent.scrollFlags and (ScrollFlags.UP or ScrollFlags.DOWN)) != 0
        if (hasHorizFlag) return true
        if (hasVertFlag) return false
        if (parent.className.contains("Horizontal", ignoreCase = true) ||
            parent.className.contains("ViewPager", ignoreCase = true)
        ) {
            return true
        }
        val directChildren = ArrayList<RawUiNode>(3)
        val childDepth = if (parentIdx + 1 < nodes.size) nodes[parentIdx + 1].depth else return false
        var j = parentIdx + 1
        while (j < nodes.size && nodes[j].depth > parent.depth && directChildren.size < 2) {
            if (nodes[j].depth == childDepth) directChildren.add(nodes[j])
            j++
        }
        if (directChildren.size < 2) return false
        val c0 = directChildren[0]
        val c1 = directChildren[1]
        return rowOverlap(c0, c1) > 0.5f && c1.left >= c0.right - 2
    }

    private fun describeScroll(node: RawUiNode, horizontalHint: Boolean): String {
        val f = node.scrollFlags
        val horizontal = horizontalHint || (f and (ScrollFlags.LEFT or ScrollFlags.RIGHT)) != 0
        if (horizontal) {
            val left = (f and (ScrollFlags.LEFT or ScrollFlags.BACKWARD)) != 0
            val right = (f and (ScrollFlags.RIGHT or ScrollFlags.FORWARD)) != 0
            return when {
                left && right -> "좌우 스크롤 가능"
                right -> "오른쪽 스크롤 가능"
                left -> "왼쪽 스크롤 가능"
                else -> "좌우 스크롤 가능"
            }
        }
        val up = (f and (ScrollFlags.UP or ScrollFlags.BACKWARD)) != 0
        val down = (f and (ScrollFlags.DOWN or ScrollFlags.FORWARD)) != 0
        return when {
            up && down -> "위아래 스크롤 가능"
            down -> "아래로 스크롤 가능"
            up -> "위로 스크롤 가능"
            else -> "스크롤 가능"
        }
    }

    private fun describeState(
        node: RawUiNode,
        role: String,
        absorbedCheckable: Boolean,
        absorbedChecked: Boolean,
    ): String {
        val states = ArrayList<String>(3)
        val checkable = node.checkable || absorbedCheckable
        val checked = if (absorbedCheckable) absorbedChecked else node.checked
        when {
            role == "스위치" -> states.add(if (checked) "켜짐" else "꺼짐")
            role == "체크박스" || role == "라디오" -> states.add(if (checked) "선택됨" else "미선택")
            checkable && checked -> states.add("선택됨")
        }
        if (node.selected) states.add("활성탭")
        if (role == "슬라이더" && !node.rangeCurrent.isNaN()) {
            val cur = node.rangeCurrent.toInt()
            val max = node.rangeMax
            if (!max.isNaN() && max > 0f && max <= 1000f && max != 100f) {
                states.add("$cur/${max.toInt()}")
            } else {
                states.add("$cur")
            }
        }
        val sd = cleanText(node.stateDescription)
        if (sd.isNotEmpty() && sd.length <= 12 && role != "스위치" && role != "체크박스" && role != "라디오") {
            states.add(sd)
        }
        return states.joinToString(" · ")
    }

    private fun roleOf(node: RawUiNode, absorbedCheckable: Boolean, isSecret: Boolean): String {
        if (node.editable) {
            return when {
                node.password -> "입력창(비밀번호·입력불가)"
                isSecret -> "입력창(보안필드·입력불가)"
                else -> "입력창"
            }
        }
        val cls = node.className
        return when {
            cls.contains("Switch", ignoreCase = true) || cls.contains("ToggleButton", ignoreCase = true) -> "스위치"
            cls.contains("CheckBox", ignoreCase = true) || cls.contains("CheckedTextView", ignoreCase = true) -> "체크박스"
            cls.contains("RadioButton", ignoreCase = true) -> "라디오"
            cls.contains("SeekBar", ignoreCase = true) || cls.contains("Slider", ignoreCase = true) || cls.contains("RatingBar", ignoreCase = true) -> "슬라이더"
            cls.contains("Spinner", ignoreCase = true) -> "드롭다운"
            cls.contains("Tab", ignoreCase = true) || cls.contains("NavigationBarItem", ignoreCase = true) -> "탭"
            node.checkable || absorbedCheckable -> "체크박스"
            cls.contains("Button", ignoreCase = true) || cls.contains("ImageButton", ignoreCase = true) || node.clickable || node.longClickable -> "버튼"
            node.heading -> "제목"
            else -> "텍스트"
        }
    }

    private fun idTail(viewId: String): String {
        if (viewId.isBlank()) return ""
        val tail = viewId.substringAfterLast('/').trim()
        return if (tail.length in 2..28) tail else ""
    }

    private fun clipLabel(text: String): String =
        if (text.length <= MAX_LABEL_CHARS) text else text.substring(0, MAX_LABEL_CHARS - 1) + "…"
}
