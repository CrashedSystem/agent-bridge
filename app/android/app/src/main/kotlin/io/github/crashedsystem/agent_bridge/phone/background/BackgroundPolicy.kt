package io.github.crashedsystem.agent_bridge.phone.background

import android.os.Build

/**
 * Policy constants and smart sensitive-word / secret-field detection ported from `dsh-Go`'s
 * `BackgroundPolicy.kt` and `SensitiveWords.kt`.
 */
object BackgroundPolicy {
    const val MIN_SUPPORTED_SDK: Int = Build.VERSION_CODES.UPSIDE_DOWN_CAKE // API 34 (Android 14)
    const val MAX_RUN_STEPS: Int = 30
    const val MAX_COLLECT_PAGES: Int = 30
    const val MAX_COLLECT_CHARS: Int = 16_000
    const val OBSERVATION_MIN_TTL_MS: Long = 30_000L
    const val OBSERVATION_DEFAULT_TTL_MS: Long = 60_000L
    const val OBSERVATION_MAX_TTL_MS: Long = 90_000L
    const val APPROVAL_TIMEOUT_MS: Long = 30_000L

    data class Viewport(val width: Int, val height: Int, val densityDpi: Int)

    val PORTRAIT_VIEWPORT = Viewport(
        width = Proto.DEFAULT_PORTRAIT_WIDTH,
        height = Proto.DEFAULT_PORTRAIT_HEIGHT,
        densityDpi = Proto.DEFAULT_DENSITY_DPI,
    )

    val LANDSCAPE_VIEWPORT = Viewport(
        width = Proto.DEFAULT_PORTRAIT_HEIGHT,
        height = Proto.DEFAULT_PORTRAIT_WIDTH,
        densityDpi = Proto.DEFAULT_DENSITY_DPI,
    )

    fun isSupportedSdk(sdkInt: Int = Build.VERSION.SDK_INT): Boolean = sdkInt >= MIN_SUPPORTED_SDK

    /**
     * Navigation / history / read-only labels that contain sensitive substrings (e.g. "구매내역",
     * "결제수단", "검색기록 삭제") and should NOT be misclassified as irreversible actions.
     */
    private val NON_ACTION_LABELS: List<String> = listOf(
        "구매내역", "주문내역", "결제내역", "송금내역", "이체내역", "거래내역",
        "구매 내역", "주문 내역", "결제 내역", "주문상세", "주문 상세", "결제수단", "결제 수단",
        "결제방법", "결제 방법", "결제관리", "결제 관리", "결제정보", "결제 정보",
        "검색기록", "검색 기록", "최근검색", "최근 검색", "검색기록 삭제", "검색어 삭제", "기록 지우기",
        "인증번호 받기", "인증번호 전송", "인증번호 재전송", "인증코드 받기",
        "order history", "purchase history", "payment method", "payment methods",
        "payment history", "billing history", "clear search", "search history",
        "get code", "resend code", "send code",
    )

    /**
     * Nouns immediately following a sensitive root that turn it into a read-only view label.
     */
    private val NOUN_AFTER_KR: List<String> = listOf(
        "내역", "기록", "상세", "수단", "방법", "정보", "관리", "설정", "목록", "조회", "검색", "안내",
    )

    /**
     * Truly irreversible, financial, destructive, or outbound-send action verbs.
     * Deliberately excludes generic navigation words like plain "확인" or "공유" to avoid false-positive nagging.
     */
    val SENSITIVE_WORDS_KR: List<String> = listOf(
        "결제", "결제하기", "송금", "송금하기", "이체", "이체하기", "출금", "충전",
        "구매", "구매하기", "주문하기", "주문완료", "주문 확정",
        "삭제", "삭제하기", "영구삭제", "탈퇴", "회원탈퇴", "초기화", "포맷", "해지", "구독해지", "언인스톨", "앱 삭제",
        "전송", "보내기", "발송", "게시", "게시하기", "업로드", "로그아웃", "계정 삭제", "권한 허용",
    )

    val SENSITIVE_WORDS_EN: List<String> = listOf(
        "pay", "checkout", "purchase", "buy now", "place order", "transfer", "withdraw", "wire",
        "delete", "erase", "factory reset", "unsubscribe", "deactivate", "uninstall",
        "send", "submit", "publish", "logout", "log out", "sign out", "grant",
    )

    private val SENSITIVE_VIEW_ID_TOKENS: Set<String> = setOf(
        "pay", "checkout", "purchase", "transfer", "withdraw", "delete", "remove", "erase",
        "send", "submit", "publish", "logout", "signout", "uninstall",
    )

    private val EDGE_NOISE_RE = Regex("""[\s·•|>/→›»()\[\]0-9,원₩$]+$""")
    private val VIEW_ID_SPLIT_RE = Regex("""[^a-zA-Z0-9]+|(?<=[a-z])(?=[A-Z])""")

    /**
     * Keywords indicating secret/credential fields (passwords, OTP codes, payment PINs, national IDs).
     */
    val SECRET_FIELD_WORDS: List<String> = listOf(
        "password", "passwd", "passcode", "pin", "otp", "totp", "cvv", "cvc", "security code",
        "verification code", "auth code", "2fa", "mfa", "card number", "credit card", "ssn",
        "비밀번호", "패스워드", "암호", "인증번호", "인증코드", "보안코드", "결제비밀번호",
        "카드번호", "유효기간", "주민등록번호", "주민번호", "계좌비밀번호",
    )

    private val EN_WORD_BOUNDARY_CACHE = HashMap<String, Regex>()

    private fun enWordRegex(word: String): Regex = synchronized(EN_WORD_BOUNDARY_CACHE) {
        EN_WORD_BOUNDARY_CACHE.getOrPut(word) {
            Regex("""(?<![a-z0-9])${Regex.escape(word)}(?![a-z0-9])""")
        }
    }

    /**
     * Smart sensitive-action detector ported from `dsh-Go`'s `SensitiveWords.confirmHit`.
     */
    fun containsSensitiveWord(text: String, viewId: String = ""): Boolean {
        val raw = text.trim()
        val lower = raw.lowercase()
        if (lower.isNotEmpty()) {
            if (NON_ACTION_LABELS.any { lower.contains(it) }) return false
            val stripped = EDGE_NOISE_RE.replace(lower, "").trim()
            val target = stripped.ifEmpty { lower }

            for (kw in SENSITIVE_WORDS_KR) {
                val idx = target.indexOf(kw)
                if (idx >= 0) {
                    val after = target.substring(idx + kw.length).trimStart()
                    if (NOUN_AFTER_KR.any { after.startsWith(it) }) continue
                    if (target.length <= 24) return true
                }
            }
            for (kw in SENSITIVE_WORDS_EN) {
                if (target.length <= 40 && enWordRegex(kw).containsMatchIn(target)) {
                    return true
                }
            }
        }
        if (viewId.isNotBlank()) {
            val tail = viewId.substringAfterLast('/')
            val tokens = tail.split(VIEW_ID_SPLIT_RE).map { it.lowercase() }
            if (tokens.any { it in SENSITIVE_VIEW_ID_TOKENS }) {
                if (lower.isEmpty() || NON_ACTION_LABELS.none { lower.contains(it) }) {
                    return true
                }
            }
        }
        return false
    }

    fun containsSecretFieldWord(text: String): Boolean {
        if (text.isBlank()) return false
        val lower = text.lowercase()
        return SECRET_FIELD_WORDS.any { w ->
            if (w.length <= 3 && w.all { it.isLetter() }) {
                enWordRegex(w).containsMatchIn(lower)
            } else {
                lower.contains(w)
            }
        }
    }

    /**
     * Determines whether an IPC error requires immediate handoff to the user instead of retry.
     */
    fun requiresImmediateHandoff(errorCode: String?): Boolean = when (errorCode) {
        Proto.ERROR.SECURE_WINDOW,
        Proto.ERROR.DEVICE_LOCKED,
        -> true
        else -> false
    }
}
