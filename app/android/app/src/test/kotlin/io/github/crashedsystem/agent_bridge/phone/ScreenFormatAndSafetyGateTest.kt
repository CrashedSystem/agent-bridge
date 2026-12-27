package io.github.crashedsystem.agent_bridge.phone

import io.github.crashedsystem.agent_bridge.phone.background.BackgroundPolicy
import io.github.crashedsystem.agent_bridge.phone.background.Proto
import io.github.crashedsystem.agent_bridge.phone.background.RawUiNode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScreenFormatAndSafetyGateTest {

    private fun node(
        text: String = "",
        desc: String = "",
        hint: String = "",
        viewId: String = "",
        className: String = "android.widget.TextView",
        top: Int = 400,
        bottom: Int = 480,
        left: Int = 20,
        right: Int = 700,
        clickable: Boolean = false,
        editable: Boolean = false,
        scrollable: Boolean = false,
        focused: Boolean = false,
        password: Boolean = false,
        depth: Int = 1,
    ): RawUiNode = RawUiNode(
        windowId = 1,
        className = className,
        viewId = viewId,
        text = text,
        contentDescription = desc,
        hintText = hint,
        left = left,
        top = top,
        right = right,
        bottom = bottom,
        clickable = clickable,
        longClickable = false,
        editable = editable,
        scrollable = scrollable,
        checkable = false,
        checked = false,
        focused = focused,
        enabled = true,
        password = password,
        visibleToUser = true,
        depth = depth,
    )

    @Test
    fun screenFormatMasksPasswordsCardsRrnAndOtpAndMarksSensitiveAndNewElements() {
        val gate = SafetyGate()
        val nodes = listOf(
            node(text = "뒤로가기", className = "android.widget.Button", top = 20, bottom = 100, clickable = true),
            node(text = "superSecret123", hint = "비밀번호", className = "android.widget.EditText", top = 300, bottom = 380, editable = true, focused = true, password = true),
            node(text = "카드 4111-1111-1111-1234", top = 400, bottom = 460),
            node(text = "주민번호 900101-1234567", top = 470, bottom = 530),
            node(text = "인증번호: 482910", top = 540, bottom = 600),
            node(text = "강남역 2호선", top = 620, bottom = 680, clickable = true),
            node(text = "결제하기", className = "android.widget.Button", top = 1420, bottom = 1540, clickable = true),
        )

        val first = ScreenFormat.format(
            screenId = "b1",
            packageName = "com.example.shop",
            appLabel = "Shop",
            nodes = nodes,
            safetyGate = gate,
        )

        assertTrue(first.text.startsWith("화면 b1 · Shop · 세로 · 키보드 숨김"))
        assertFalse("Raw password must never appear", first.text.contains("superSecret123"))
        assertFalse("Raw card number must never appear", first.text.contains("4111-1111-1111-1234"))
        assertFalse("Raw RRN must never appear", first.text.contains("900101-1234567"))
        assertFalse("Raw OTP must never appear", first.text.contains("482910"))
        assertTrue(first.text.contains(ScreenFormat.MASK))
        assertTrue("Sensitive payment button must be prefixed with ⚠", first.text.contains("⚠["))
        assertFalse("Enough readable text nodes should not trigger POOR_TREE", first.poorTree)

        // Second snapshot adds a new result item -> must be marked with '+'
        val prevKeys = first.elements.map { it.fingerprint.diffKey() }.toSet()
        val second = ScreenFormat.format(
            screenId = "b2",
            packageName = "com.example.shop",
            appLabel = "Shop",
            nodes = nodes + node(text = "신규 항목", top = 700, bottom = 760, clickable = true),
            safetyGate = gate,
            previousDiffKeys = prevKeys,
        )
        assertTrue("Newly appeared item must be marked with '+'", second.text.contains("+["))
    }

    @Test
    fun screenFormatEnforces3000CharBudgetAndPoorTreeHint() {
        val gate = SafetyGate()

        // 1) Over-budget tree must truncate cleanly within 3,000 chars
        val hugeNodes = (1..160).map { i ->
            node(
                text = "항목 번호 $i 매우 긴 설명 텍스트로 화면 압축 예산 테스트를 진행합니다",
                top = 200 + i * 8,
                bottom = 208 + i * 8,
                clickable = true,
            )
        }
        val formattedHuge = ScreenFormat.format(
            screenId = "b9",
            packageName = "com.example.list",
            appLabel = "ListApp",
            nodes = hugeNodes,
            safetyGate = gate,
        )
        assertTrue(formattedHuge.truncated)
        assertTrue("Output length ${formattedHuge.text.length} exceeded 3000", formattedHuge.text.length <= ScreenFormat.MAX_CHARS)

        // 2) Sparse tree (< 5 readable texts) must set poorTree=true and include [POOR_TREE] hint
        val sparseNodes = listOf(
            node(text = "Play", top = 400, bottom = 500, clickable = true),
            node(text = "", top = 520, bottom = 900, clickable = true),
        )
        val formattedSparse = ScreenFormat.format(
            screenId = "b10",
            packageName = "com.example.game",
            appLabel = "CanvasGame",
            nodes = sparseNodes,
            safetyGate = gate,
        )
        assertTrue(formattedSparse.poorTree)
        assertTrue(formattedSparse.text.contains("[POOR_TREE]"))
        assertTrue(formattedSparse.text.contains("screen(image=true)"))
    }

    @Test
    fun safetyGateBlocksFinanceVaultSystemAndOwnPackagesAndSecretFields() {
        val gate = SafetyGate(ownPackage = Proto.APP_PACKAGE)

        // Blocked finance / wallet / password manager apps
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("viva.republica.toss", forOpen = true).kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("com.kakaobank.channel", forOpen = true).kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("com.onepassword.android", forOpen = true).kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("com.custom.mobilebank.app", forOpen = true).kind)

        // Blocked system pages & Shizuku itself
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("com.android.settings").kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("com.google.android.permissioncontroller").kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("com.android.packageinstaller").kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_HANDOFF, gate.checkPackageAccess("moe.shizuku.privileged.api").kind)

        // Own app protection
        assertEquals(SafetyGate.DecisionKind.BLOCK_SELF, gate.checkPackageAccess(Proto.APP_PACKAGE).kind)

        // Secret fields blocked natively
        val pwdNode = node(hint = "비밀번호 입력", editable = true, password = true)
        val otpNode = node(hint = "인증번호 6자리", editable = true, password = false)
        assertEquals(SafetyGate.DecisionKind.BLOCK_SECRET, gate.checkType("com.example.app", pwdNode, submit = false).kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_SECRET, gate.checkType("com.example.app", otpNode, submit = false).kind)
        assertEquals(SafetyGate.DecisionKind.BLOCK_SECRET, gate.checkTap("com.example.app", "비밀번호", pwdNode).kind)
    }

    @Test
    fun safetyGateApprovalPolicySupportsAllowOnceAllowTurnCancelAndBlocksDuringInjection() {
        var nextChoice = SafetyGate.ApprovalChoice.CANCEL
        var promptCount = 0
        val gate = SafetyGate(
            approvalHandler = {
                promptCount++
                nextChoice
            },
        )

        // First app entry requires approval
        val openV = gate.checkPackageAccess("com.example.notes", forOpen = true)
        assertEquals(SafetyGate.DecisionKind.REQUIRE_APPROVAL, openV.kind)

        // Cancel -> blocked with handoff
        nextChoice = SafetyGate.ApprovalChoice.CANCEL
        assertTrue(gate.enforce(openV, "open", "com.example.notes").blocked)
        assertEquals(1, promptCount)

        // Allow once -> allowed, and subsequent open in same turn no longer asks for first-entry
        nextChoice = SafetyGate.ApprovalChoice.ALLOW_ONCE
        assertTrue(gate.enforce(openV, "open", "com.example.notes").allowed)
        assertTrue(gate.checkPackageAccess("com.example.notes", forOpen = true).allowed)

        // Sensitive tap still asks until ALLOW_TURN is chosen
        val sendV = gate.checkTap("com.example.notes", "메시지 전송", node(text = "메시지 전송", clickable = true))
        assertEquals(SafetyGate.DecisionKind.REQUIRE_APPROVAL, sendV.kind)
        nextChoice = SafetyGate.ApprovalChoice.ALLOW_TURN
        assertTrue(gate.enforce(sendV, "tap", "com.example.notes").allowed)

        // After ALLOW_TURN, submit=true and tap_xy on same package are allowed for this turn
        assertTrue(gate.checkType("com.example.notes", node(hint = "검색", editable = true), submit = true).allowed)
        assertTrue(gate.checkRawCoordinateAction("com.example.notes", "tap(100,200)").allowed)

        // Resetting turn restores approval requirement
        gate.resetTurn()
        assertEquals(
            SafetyGate.DecisionKind.REQUIRE_APPROVAL,
            gate.checkType("com.example.notes", node(hint = "검색", editable = true), submit = true).kind,
        )

        // Touch injection active blocks approval UI clicks
        gate.setInjectionInProgress(true)
        assertTrue(gate.enforce(sendV, "tap", "com.example.notes").blocked)
        gate.setInjectionInProgress(false)
    }

    @Test
    fun fixedToolCatalogContainsExactTenToolsAndPolicyRules() {
        assertEquals(
            listOf("apps", "open", "screen", "tap", "type", "scroll", "key", "run", "tap_xy", "handoff"),
            PhoneToolCatalog.TOOLS.map { it.name },
        )
        assertEquals(10, PhoneToolCatalog.toJsonList().size)
        assertTrue(PhoneAgentPrompt.SYSTEM_SECTION.contains("handoff"))
        assertTrue(PhoneAgentPrompt.SYSTEM_SECTION.contains("SafetyGate"))
        assertTrue(BackgroundPolicy.isSupportedSdk(34))
        assertFalse(BackgroundPolicy.isSupportedSdk(33))
    }
}
