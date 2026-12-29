package io.github.crashedsystem.agent_bridge.phone

import io.github.crashedsystem.agent_bridge.phone.background.BackgroundPolicy
import io.github.crashedsystem.agent_bridge.phone.background.Proto
import io.github.crashedsystem.agent_bridge.phone.background.RawUiNode
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native security gate enforcing hard safety boundaries independent of LLM prompts.
 *
 * Ported from `dsh-Go`'s `SafetyGate.kt`:
 * - Blocks banking, brokerage, payment, wallet, password manager, and authenticator apps.
 * - Blocks protected Android system pages (Settings, PermissionController, PackageInstaller, SystemUI).
 * - Blocks self-interaction ([OWN_PACKAGE]) so the AI cannot tap its own approval card or settings.
 * - Blocks typing into password / OTP / PIN / card fields without logging secret values.
 * - Waives `submit=true` confirmation for safe search widgets (`SearchView` / search inputs) while
 *   still confirming real message sends, forms, sensitive taps, first app entry, and `tap_xy`.
 */
class SafetyGate(
    private val ownPackage: String = Proto.APP_PACKAGE,
    extraDeniedPackages: Set<String> = emptySet(),
    private val approvalHandler: ApprovalHandler? = null,
) {
    enum class DecisionKind {
        ALLOW,
        REQUIRE_APPROVAL,
        BLOCK_HANDOFF,
        BLOCK_SECRET,
        BLOCK_SELF,
    }

    data class GateVerdict(
        val kind: DecisionKind,
        val reason: String = "",
        val approvalTitle: String = "",
        val approvalDetail: String = "",
    ) {
        val allowed: Boolean get() = kind == DecisionKind.ALLOW
        val needsApproval: Boolean get() = kind == DecisionKind.REQUIRE_APPROVAL
        val blocked: Boolean get() = kind == DecisionKind.BLOCK_HANDOFF ||
            kind == DecisionKind.BLOCK_SECRET ||
            kind == DecisionKind.BLOCK_SELF
    }

    enum class ApprovalChoice {
        ALLOW_ONCE,
        ALLOW_TURN,
        CANCEL,
    }

    data class ApprovalPrompt(
        val action: String,
        val packageName: String,
        val title: String,
        val detail: String,
        val timeoutMs: Long = BackgroundPolicy.APPROVAL_TIMEOUT_MS,
    )

    fun interface ApprovalHandler {
        /**
         * Displays a native approval card to the user and blocks up to [ApprovalPrompt.timeoutMs]
         * (30s default), returning [ApprovalChoice.CANCEL] on timeout or rejection.
         */
        fun requestApproval(prompt: ApprovalPrompt): ApprovalChoice
    }

    companion object {
        val DEFAULT_DENY_PACKAGES: Set<String> = setOf(
            // Korean finance / banking / payment
            "viva.republica.toss",
            "com.kakaobank.channel",
            "com.kakaopay.app",
            "com.kbstar.kbbank",
            "com.kbcard.cxh.appcard",
            "com.shinhan.sbanking",
            "com.shcard.smartpay",
            "com.wooribank.smart.npib",
            "com.hanabank.ebk.channel.android.hananbank",
            "nh.smart.banking",
            "com.ibk.android.ionbank",
            "com.nhn.android.naverpay",
            "com.samsung.android.spay",
            "com.samsung.android.samsungpay.gear",
            "com.samsung.android.wallet",
            "com.kiwoom.heromts",
            "com.miraeasset.trade",
            "com.kbsec.mts.iplustarngm2",
            "com.truefriend.neosmartarenewal",
            "com.samsungpop.android.mpop",
            "com.nhwm.mts",
            "com.shinhaninvest.nsmts",
            "com.pass.skt",
            "com.kt.ktauth",
            "com.lguplus.smartotp",
            // Global & CN finance / wallets / password managers / authenticators
            "com.eg.android.AlipayGphone",
            "com.unionpay",
            "com.google.android.apps.walletnfcrel",
            "com.google.android.apps.nbu.paisa.user",
            "com.paypal.android.p2pmobile",
            "com.venmo",
            "com.squareup.cash",
            "com.coinbase.android",
            "com.binance.dev",
            "com.onepassword.android",
            "com.agilebits.onepassword",
            "com.x8bit.bitwarden",
            "keepass2android.keepass2android",
            "com.lastpass.lpandroid",
            "com.dashlane",
            "com.google.android.apps.authenticator2",
            "com.azure.authenticator",
            "com.authy.authy",
        )

        val PROTECTED_SYSTEM_PACKAGES: Set<String> = setOf(
            "com.android.settings",
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.android.packageinstaller",
            "com.google.android.packageinstaller",
            "com.android.systemui",
            "com.android.keychain",
            "com.android.vpndialogs",
            "com.android.certinstaller",
            "com.samsung.android.lool",
            "com.samsung.android.SettingsReceiver",
            "com.miui.securitycenter",
            "com.coloros.safecenter",
            "com.oplus.safecenter",
            "com.vivo.permissionmanager",
            "com.huawei.systemmanager",
            "moe.shizuku.privileged.api",
        )

        private val DENY_PACKAGE_KEYWORDS = listOf(
            "kakaobank", "kakaopay", "samsungpay", "naverpay", "kbbank", "shinhan",
            "wooribank", "hanabank", "ibk.android", "nh.smart", "mobilebank",
            "banking", "wallet", "password", "1password", "bitwarden", "keepass",
            "authenticator", "smartotp", "securesms", "crypto", "exchange",
        )
    }

    private val deniedPackages: Set<String> = DEFAULT_DENY_PACKAGES + extraDeniedPackages
    private val turnAllowedPackages = ConcurrentHashMap.newKeySet<String>()
    private val seenPackagesInTurn = ConcurrentHashMap.newKeySet<String>()
    private val injectionInProgress = AtomicBoolean(false)

    fun resetTurn() {
        turnAllowedPackages.clear()
        seenPackagesInTurn.clear()
    }

    fun setInjectionInProgress(active: Boolean) {
        injectionInProgress.set(active)
    }

    fun isInjectionInProgress(): Boolean = injectionInProgress.get()

    fun isOwnPackage(pkg: String): Boolean = pkg.isNotBlank() && pkg.equals(ownPackage, ignoreCase = true)

    fun isProtectedSystemPackage(pkg: String): Boolean {
        if (pkg.isBlank()) return false
        val lower = pkg.lowercase()
        return PROTECTED_SYSTEM_PACKAGES.any { it.equals(lower, ignoreCase = true) } ||
            lower.endsWith(".permissioncontroller") ||
            lower.endsWith(".packageinstaller")
    }

    fun isDeniedFinanceOrVaultPackage(pkg: String): Boolean {
        if (pkg.isBlank()) return false
        val lower = pkg.lowercase()
        if (deniedPackages.any { it.equals(lower, ignoreCase = true) }) return true
        return DENY_PACKAGE_KEYWORDS.any { kw -> lower.contains(kw) }
    }

    /**
     * Checks whether reading or opening [packageName] is permitted at all.
     */
    fun checkPackageAccess(packageName: String, forOpen: Boolean = false): GateVerdict {
        val pkg = packageName.trim()
        if (isOwnPackage(pkg)) {
            return GateVerdict(
                kind = DecisionKind.BLOCK_SELF,
                reason = "자체 앱($ownPackage) 화면은 AI가 직접 조작할 수 없습니다. 사용자에게 인계하세요.",
            )
        }
        if (isProtectedSystemPackage(pkg)) {
            return GateVerdict(
                kind = DecisionKind.BLOCK_HANDOFF,
                reason = "시스템 보호 화면($pkg)은 보안상 차단됩니다. 사용자에게 인계(handoff)하세요.",
            )
        }
        if (isDeniedFinanceOrVaultPackage(pkg)) {
            return GateVerdict(
                kind = DecisionKind.BLOCK_HANDOFF,
                reason = "금융·결제·비밀번호 관리자 앱($pkg)은 안전 정책에 의해 전면 차단됩니다. 사용자에게 인계(handoff)하세요.",
            )
        }
        if (forOpen && pkg.isNotEmpty() && !seenPackagesInTurn.contains(pkg) && !turnAllowedPackages.contains(pkg)) {
            return GateVerdict(
                kind = DecisionKind.REQUIRE_APPROVAL,
                reason = "이번 턴에서 앱($pkg)에 처음 진입합니다.",
                approvalTitle = "백그라운드 앱 실행 승인",
                approvalDetail = "AI가 백그라운드 가상 디스플레이에서 '$pkg' 앱을 열려고 합니다.",
            )
        }
        return GateVerdict(DecisionKind.ALLOW)
    }

    fun isSecretField(node: RawUiNode): Boolean {
        if (node.password) return true
        val combined = listOf(node.viewId, node.hintText, node.contentDescription, node.text)
            .filter { it.isNotBlank() }
            .joinToString(" ")
        return BackgroundPolicy.containsSecretFieldWord(combined)
    }

    fun isSensitiveNode(node: RawUiNode): Boolean {
        if (isSecretField(node)) return true
        val combined = listOf(node.text, node.contentDescription, node.hintText)
            .filter { it.isNotBlank() }
            .joinToString(" ")
        return BackgroundPolicy.containsSensitiveWord(combined, node.viewId)
    }

    /**
     * Search boxes (SearchView / search viewId / "검색" hint) are safe to submit with Enter
     * without popping an approval card (ported from `dsh-Go`'s `isSearchInput`).
     */
    fun isSearchInput(node: RawUiNode?): Boolean {
        if (node == null) return false
        if (isSecretField(node)) return false
        if (node.className.contains("SearchView", ignoreCase = true) ||
            node.className.contains("SearchAutoComplete", ignoreCase = true)
        ) {
            return true
        }
        val vid = node.viewId.substringAfterLast('/').lowercase()
        if (vid.contains("search") || vid.contains("query")) return true
        val hint = listOf(node.hintText, node.contentDescription).joinToString(" ").lowercase()
        return hint.contains("검색") || hint.contains("search") || hint.contains("찾기")
    }

    fun checkTap(packageName: String, label: String, node: RawUiNode?): GateVerdict {
        val pkgVerdict = checkPackageAccess(packageName, forOpen = false)
        if (pkgVerdict.blocked) return pkgVerdict

        if (node != null && isSecretField(node)) {
            return GateVerdict(
                kind = DecisionKind.BLOCK_SECRET,
                reason = "비밀번호·인증코드·결제 보안 필드는 AI가 조작할 수 없습니다. 즉시 handoff 하세요.",
            )
        }

        val sensitive = (node != null && isSensitiveNode(node)) ||
            BackgroundPolicy.containsSensitiveWord(label, node?.viewId.orEmpty())
        if (sensitive && !turnAllowedPackages.contains(packageName)) {
            return GateVerdict(
                kind = DecisionKind.REQUIRE_APPROVAL,
                reason = "민감한 버튼('$label')을 누르려고 합니다.",
                approvalTitle = "민감 동작 실행 승인",
                approvalDetail = "앱 '$packageName'에서 '$label' 버튼을 누를까요?",
            )
        }
        return GateVerdict(DecisionKind.ALLOW)
    }

    fun checkType(packageName: String, targetNode: RawUiNode?, submit: Boolean): GateVerdict {
        val pkgVerdict = checkPackageAccess(packageName, forOpen = false)
        if (pkgVerdict.blocked) return pkgVerdict

        if (targetNode != null && isSecretField(targetNode)) {
            return GateVerdict(
                kind = DecisionKind.BLOCK_SECRET,
                reason = "비밀번호·인증코드·카드번호 입력란에는 텍스트를 입력할 수 없습니다. 즉시 handoff 하세요.",
            )
        }
        if (submit && !isSearchInput(targetNode) && !turnAllowedPackages.contains(packageName)) {
            return GateVerdict(
                kind = DecisionKind.REQUIRE_APPROVAL,
                reason = "submit=true로 입력을 즉시 제출합니다.",
                approvalTitle = "입력 제출(전송) 승인",
                approvalDetail = "앱 '$packageName'의 입력창에 텍스트를 입력하고 즉시 제출할까요?",
            )
        }
        return GateVerdict(DecisionKind.ALLOW)
    }

    fun checkRawCoordinateAction(packageName: String, actionDesc: String): GateVerdict {
        val pkgVerdict = checkPackageAccess(packageName, forOpen = false)
        if (pkgVerdict.blocked) return pkgVerdict

        if (!turnAllowedPackages.contains(packageName)) {
            return GateVerdict(
                kind = DecisionKind.REQUIRE_APPROVAL,
                reason = "픽셀 좌표 기반 조작(tap_xy)은 사용자 확인이 필요합니다.",
                approvalTitle = "좌표 기반 조작 승인",
                approvalDetail = "앱 '$packageName'에서 좌표 동작($actionDesc)을 실행할까요?",
            )
        }
        return GateVerdict(DecisionKind.ALLOW)
    }

    /**
     * Resolves a [GateVerdict]: if [DecisionKind.REQUIRE_APPROVAL], prompts the user via
     * [approvalHandler] (blocking clicks if [injectionInProgress] is active) and records
     * `ALLOW_TURN` / first-seen app state.
     */
    fun enforce(
        verdict: GateVerdict,
        action: String,
        packageName: String,
    ): GateVerdict {
        if (verdict.blocked) return verdict
        if (verdict.allowed) {
            if (packageName.isNotBlank()) seenPackagesInTurn.add(packageName)
            return verdict
        }

        if (injectionInProgress.get()) {
            return GateVerdict(
                kind = DecisionKind.BLOCK_HANDOFF,
                reason = "터치 입력 주입 중에는 승인 요청을 처리할 수 없습니다.",
            )
        }

        val handler = approvalHandler
            ?: return GateVerdict(
                kind = DecisionKind.BLOCK_HANDOFF,
                reason = "사용자 승인 핸들러가 연결되어 있지 않아 '${verdict.approvalTitle}' 동작을 중단했습니다. handoff 하세요.",
            )

        val choice = try {
            handler.requestApproval(
                ApprovalPrompt(
                    action = action,
                    packageName = packageName,
                    title = verdict.approvalTitle.ifBlank { "AI 기기 제어 승인" },
                    detail = verdict.approvalDetail.ifBlank { verdict.reason },
                    timeoutMs = BackgroundPolicy.APPROVAL_TIMEOUT_MS,
                ),
            )
        } catch (_: Throwable) {
            ApprovalChoice.CANCEL
        }

        return when (choice) {
            ApprovalChoice.ALLOW_ONCE -> {
                if (packageName.isNotBlank()) seenPackagesInTurn.add(packageName)
                GateVerdict(DecisionKind.ALLOW)
            }
            ApprovalChoice.ALLOW_TURN -> {
                if (packageName.isNotBlank()) {
                    seenPackagesInTurn.add(packageName)
                    turnAllowedPackages.add(packageName)
                }
                GateVerdict(DecisionKind.ALLOW)
            }
            ApprovalChoice.CANCEL -> GateVerdict(
                kind = DecisionKind.BLOCK_HANDOFF,
                reason = "사용자가 동작을 취소했거나 30초 응답 시간이 초과되었습니다.",
            )
        }
    }
}
