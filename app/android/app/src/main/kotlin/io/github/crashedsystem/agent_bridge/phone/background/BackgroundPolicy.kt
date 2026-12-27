package io.github.crashedsystem.agent_bridge.phone.background

import android.os.Build

/**
 * Policy constants and pure helper rules for Android 14+ background virtual display control.
 */
object BackgroundPolicy {
    const val MIN_SUPPORTED_SDK: Int = Build.VERSION_CODES.UPSIDE_DOWN_CAKE // API 34 (Android 14)
    const val MAX_RUN_STEPS: Int = 30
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
     * Keywords indicating irreversible, financial, communication, or destructive UI actions
     * that must be marked with `⚠` and require explicit native user confirmation.
     */
    val SENSITIVE_WORDS: List<String> = listOf(
        // Korean
        "결제", "송금", "이체", "출금", "입금", "충전", "구매", "주문", "결제하기", "주문하기",
        "삭제", "제거", "탈퇴", "초기화", "포맷", "해지", "취소하기",
        "전송", "보내기", "발송", "공유", "게시", "등록", "댓글", "승인", "허용", "설치", "제거",
        "비밀번호", "인증", "로그인", "서명", "확인",
        // English
        "pay", "payment", "checkout", "purchase", "buy", "order", "transfer", "withdraw", "wire",
        "delete", "remove", "erase", "reset", "unsubscribe", "deactivate", "uninstall",
        "send", "submit", "post", "publish", "share", "approve", "allow", "grant", "confirm", "sign in", "log in",
    )

    /**
     * Keywords indicating secret/credential fields (passwords, OTP codes, payment PINs, national IDs).
     */
    val SECRET_FIELD_WORDS: List<String> = listOf(
        "password", "passwd", "passcode", "pin", "otp", "totp", "cvv", "cvc", "security code",
        "verification code", "auth code", "2fa", "mfa", "card number", "credit card", "ssn",
        "비밀번호", "패스워드", "암호", "인증번호", "인증코드", "보안코드", "결제비밀번호",
        "카드번호", "유효기간", "주민등록번호", "주민번호", "계좌비밀번호",
    )

    fun containsSensitiveWord(text: String): Boolean {
        if (text.isBlank()) return false
        val lower = text.lowercase()
        return SENSITIVE_WORDS.any { w -> lower.contains(w) }
    }

    fun containsSecretFieldWord(text: String): Boolean {
        if (text.isBlank()) return false
        val lower = text.lowercase()
        return SECRET_FIELD_WORDS.any { w -> lower.contains(w) }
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
