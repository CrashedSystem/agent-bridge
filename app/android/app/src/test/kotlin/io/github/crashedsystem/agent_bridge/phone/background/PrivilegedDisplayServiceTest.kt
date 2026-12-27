package io.github.crashedsystem.agent_bridge.phone.background

import android.os.Bundle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PrivilegedDisplayServiceTest {

    @Test
    fun callerUidGuardAllowsAppAndSelfAndRejectsOthersOrUnresolvedAppUid() {
        assertTrue(CallerUidGuard.isAllowed(callingUid = 10234, appUid = 10234, myUid = 2000))
        assertTrue(CallerUidGuard.isAllowed(callingUid = 2000, appUid = 10234, myUid = 2000))
        assertFalse(CallerUidGuard.isAllowed(callingUid = 10999, appUid = 10234, myUid = 2000))
        assertFalse(CallerUidGuard.isAllowed(callingUid = 10234, appUid = -1, myUid = 2000))
    }

    @Test
    fun rejectsWrongCallerUidWithIdentityChangedOnExecute() {
        val service = PrivilegedDisplayService(
            appUid = 10234,
            callerUidProvider = { 10999 }, // spoofed / unrelated app UID
            myUidProvider = { 2000 },      // shell UID
        )

        try {
            service.execute(Bundle())
            fail("Expected SecurityException(identityChanged) for unauthorized caller UID")
        } catch (sec: SecurityException) {
            assertEquals(Proto.ERROR.IDENTITY_CHANGED, sec.message)
        }
    }

    @Test
    fun rejectsWrongCallerUidOnDestroyTransaction() {
        var exitCode: Int? = null
        val service = PrivilegedDisplayService(
            appUid = 10234,
            callerUidProvider = { 10999 },
            myUidProvider = { 2000 },
            exitHandler = { exitCode = it },
        )

        try {
            service.invokeShizukuDestroyForTest()
            fail("Expected SecurityException on unauthorized SHIZUKU_DESTROY_TRANSACTION")
        } catch (sec: SecurityException) {
            assertEquals(Proto.ERROR.IDENTITY_CHANGED, sec.message)
        }
        assertEquals(null, exitCode)
    }

    @Test
    fun allowsAppUidAndReturnsProbeResponseWithShellUidAndScopeLimit() {
        val service = PrivilegedDisplayService(
            appUid = 10234,
            callerUidProvider = { 10234 },
            myUidProvider = { 2000 },
        )

        val res = service.executeParams(
            mapOf(
                Proto.KEY.PROTOCOL_VERSION to Proto.VERSION,
                Proto.KEY.OP to Proto.OP.PROBE,
            ),
        )
        assertEquals(true, res[Proto.KEY.OK])
        assertEquals(2000, res[Proto.KEY.UID])
        assertEquals(Proto.SCOPE_LIMIT, res[Proto.KEY.SCOPE_LIMIT])
        assertEquals(Proto.VERSION, res[Proto.KEY.PROTOCOL_VERSION])
    }

    @Test
    fun rejectsMismatchedProtocolVersionWithIdentityChanged() {
        val service = PrivilegedDisplayService(
            appUid = 10234,
            callerUidProvider = { 10234 },
            myUidProvider = { 2000 },
        )

        val res = service.executeParams(
            mapOf(
                Proto.KEY.PROTOCOL_VERSION to (Proto.VERSION + 99),
                Proto.KEY.OP to Proto.OP.PROBE,
            ),
        )
        assertEquals(false, res[Proto.KEY.OK])
        assertEquals(Proto.ERROR.IDENTITY_CHANGED, res[Proto.KEY.ERROR])
    }

    @Test
    fun shizukuDestroyTransactionCleansHostAndExitsZeroForAuthorizedCaller() {
        var destroyed = false
        var exitCode: Int? = null
        val handler = object : PrivilegedDisplayService.RequestHandler {
            override fun handle(request: Bundle): Bundle = Proto.okBundle()
            override fun destroyAll() {
                destroyed = true
            }
        }
        val service = PrivilegedDisplayService(
            appUid = 10234,
            callerUidProvider = { 10234 },
            myUidProvider = { 2000 },
            exitHandler = { exitCode = it },
            handler = handler,
        )

        service.invokeShizukuDestroyForTest()
        assertTrue(destroyed)
        assertEquals(0, exitCode)
    }

    @Test
    fun descriptorAndTransactionConstantsMatchSpec() {
        assertEquals(
            "io.github.crashedsystem.agent_bridge.phone.background.IPrivilegedDisplay",
            IPrivilegedDisplay.Stub.DESCRIPTOR,
        )
        assertEquals(16777115, IPrivilegedDisplay.Stub.SHIZUKU_DESTROY_TRANSACTION)
    }
}
