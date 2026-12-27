package io.github.crashedsystem.agent_bridge.phone.background

import android.os.Bundle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PrivilegedDisplayHostTest {

    private class FakeSlot(private val failRelease: Boolean = false) : PrivilegedDisplayHost.DisplaySlot {
        var created = false
        var released = false
        var launchedPkg: String? = null

        override fun create(width: Int, height: Int, densityDpi: Int): Bundle {
            created = true
            return Bundle()
        }

        override fun launch(pkg: String): Bundle {
            launchedPkg = pkg
            return Bundle()
        }

        override fun read(includeImage: Boolean): Bundle = Bundle()
        override fun tap(x: Float, y: Float, longPress: Boolean, deadlineMs: Long): Bundle = Bundle()
        override fun scroll(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long): Bundle = Bundle()
        override fun text(text: String, submit: Boolean): Bundle = Bundle()
        override fun key(keyCode: Int): Bundle = Bundle()
        override fun handoffToMain(): Bundle = Bundle()
        override fun release(): Bundle {
            if (failRelease) throw IllegalStateException("stuck task")
            released = true
            return Bundle()
        }
    }

    @Test
    fun virtualDisplayFlagSpecRequiresAllSixFlagsAndNeverSetsSecure() {
        val fakeFlags = mapOf(
            "VIRTUAL_DISPLAY_FLAG_PUBLIC" to 0x01,
            "VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY" to 0x08,
            "VIRTUAL_DISPLAY_FLAG_SUPPORTS_TOUCH" to 0x40,
            "VIRTUAL_DISPLAY_FLAG_TRUSTED" to 0x400,
            "VIRTUAL_DISPLAY_FLAG_OWN_FOCUS" to 0x4000,
            "VIRTUAL_DISPLAY_FLAG_STEAL_TOP_FOCUS_DISABLED" to 0x10000,
            "VIRTUAL_DISPLAY_FLAG_SECURE" to 0x04,
        )

        val resolved = VirtualDisplayFlagSpec.resolveRequiredFlags { fakeFlags[it] }
        assertEquals(0x01 or 0x08 or 0x40 or 0x400 or 0x4000 or 0x10000, resolved)
        assertEquals(0, resolved and 0x04) // VIRTUAL_DISPLAY_FLAG_SECURE MUST NEVER BE SET
    }

    @Test
    fun virtualDisplayFlagSpecThrowsDisplayUnsupportedIfAnyMandatoryFlagMissing() {
        for (missing in VirtualDisplayFlagSpec.REQUIRED_FLAG_NAMES) {
            val map = VirtualDisplayFlagSpec.REQUIRED_FLAG_NAMES
                .filter { it != missing }
                .withIndex()
                .associate { (idx, name) -> name to (1 shl idx) }
            try {
                VirtualDisplayFlagSpec.resolveRequiredFlags { map[it] }
                fail("Expected PrivilegedFault(displayUnsupported) when $missing is missing")
            } catch (fault: PrivilegedFault) {
                assertEquals(Proto.ERROR.DISPLAY_UNSUPPORTED, fault.code)
            }
        }
    }

    @Test
    fun hostEnforcesMaxThreeOwnerScopesAndFreesSlotOnRelease() {
        val created = LinkedHashMap<String, FakeSlot>()
        val host = PrivilegedDisplayHost(
            scopeLimit = 3,
            slotFactory = { owner -> FakeSlot().also { created[owner] = it } },
            forTest = true,
        )

        assertEquals("ok", host.handleOpForTest(Proto.OP.CREATE, "owner-1"))
        assertEquals("ok", host.handleOpForTest(Proto.OP.CREATE, "owner-2"))
        assertEquals("ok", host.handleOpForTest(Proto.OP.CREATE, "owner-3"))
        assertEquals(3, host.activeOwnerCount())

        // 4th distinct owner must be rejected with scopeLimitReached
        assertEquals(Proto.ERROR.SCOPE_LIMIT_REACHED, host.handleOpForTest(Proto.OP.CREATE, "owner-4"))
        assertEquals(3, host.activeOwnerCount())

        // Releasing owner-2 frees a slot for owner-4
        assertEquals("ok", host.handleOpForTest(Proto.OP.RELEASE, "owner-2"))
        assertTrue(created["owner-2"]!!.released)
        assertEquals(2, host.activeOwnerCount())
        assertEquals("ok", host.handleOpForTest(Proto.OP.CREATE, "owner-4"))
        assertEquals(3, host.activeOwnerCount())

        // destroyAll releases all remaining slots
        host.destroyAll()
        assertEquals(0, host.activeOwnerCount())
        assertTrue(created["owner-1"]!!.released)
        assertTrue(created["owner-3"]!!.released)
        assertTrue(created["owner-4"]!!.released)
    }

    @Test
    fun hostRequiresReleaseReceiptAndTracksReleasePendingOnFailure() {
        val host = PrivilegedDisplayHost(
            scopeLimit = 3,
            slotFactory = { owner -> FakeSlot(failRelease = owner == "stuck") },
            forTest = true,
        )

        // Missing releaseReceipt=1 rejected
        assertEquals(Proto.ERROR.INVALID_ARGUMENT, host.handleOpForTest(Proto.OP.CREATE, "stuck", releaseReceipt = 0))
        assertEquals("ok", host.handleOpForTest(Proto.OP.CREATE, "stuck", releaseReceipt = 1))

        // Failed release marks owner as releasePending and blocks subsequent non-release ops
        assertEquals(Proto.ERROR.RELEASE_PENDING, host.handleOpForTest(Proto.OP.RELEASE, "stuck", releaseReceipt = 1))
        assertTrue(host.hasReleasePending("stuck"))
        assertEquals(Proto.ERROR.RELEASE_PENDING, host.handleOpForTest(Proto.OP.LAUNCH, "stuck", pkg = "com.example.app"))

        host.destroyAll()
        assertFalse(host.hasReleasePending("stuck"))
    }
}
